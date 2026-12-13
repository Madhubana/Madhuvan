-- Madhuvan Dairy & Ice Cream - Supabase schema + RLS (run once in SQL Editor)
create extension if not exists pgcrypto;

-- ===== Tables =====
create table profiles(id uuid primary key references auth.users on delete cascade, full_name text, phone text, created_at timestamptz default now());
create table admin_users(user_id uuid primary key references auth.users on delete cascade, name text, role text not null check(role in('admin','staff')), active boolean default true, created_at timestamptz default now());
create table customers(id uuid primary key default gen_random_uuid(), user_id uuid unique references auth.users on delete cascade, name text not null, phone text not null, address text, created_at timestamptz default now());
create table categories(id text primary key, name text not null, name_hi text, sort int default 0, active boolean default true);
create table products(id text primary key, name text not null, category_id text references categories on update cascade, unit text not null default 'pc' check(unit in('pc','kg')), price numeric(10,2) not null check(price>=0), image_url text, available boolean default true, sort int default 0, created_at timestamptz default now());
create table inventory(product_id text primary key references products on delete cascade on update cascade, track boolean default false, stock numeric default 0 check(stock>=0), low_stock_at numeric default 5);
create table shop_settings(id int primary key default 1 check(id=1), name text, address text, whatsapp text, phone text, hours text, delivery_open boolean default true, delivery_note text, free_delivery_above numeric(10,2) default 249);
create table delivery_zones(id uuid primary key default gen_random_uuid(), name text not null, charge numeric(10,2) default 0 check(charge>=0), min_order numeric(10,2) default 0 check(min_order>=0), enabled boolean default true, instructions text);
create table orders(id text primary key, user_id uuid not null references auth.users, name text not null, phone text not null, address text not null, zone_id uuid references delivery_zones, notes text,
  subtotal numeric(10,2) not null, delivery_charge numeric(10,2) not null default 0, total numeric(10,2) not null,
  payment_method text not null default 'COD' check(payment_method='COD'),
  status text not null default 'Order Placed' check(status in('Order Placed','Confirmed','Processing','Ready for Dispatch','Out for Delivery','Delivered','Cancelled')),
  created_at timestamptz default now(), updated_at timestamptz default now());
create table order_items(id bigserial primary key, order_id text not null references orders on delete cascade, product_id text references products on delete set null, name text not null, unit_price numeric(10,2) not null, qty numeric(10,2) not null check(qty>0));
create table notifications(id bigserial primary key, order_id text references orders on delete cascade, user_id uuid, audience text not null check(audience in('customer','staff')), channel text not null check(channel in('web','whatsapp')), event text not null, message text, status text default 'pending', read boolean default false, created_at timestamptz default now());
create index on orders(user_id, created_at desc); create index on orders(status); create index on notifications(user_id, read);

-- ===== Role helpers =====
create function is_staff() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from admin_users where user_id=auth.uid() and active) $$;
create function is_admin() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from admin_users where user_id=auth.uid() and active and role='admin') $$;

-- ===== Auto profile/customer on signup =====
create function on_signup() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into profiles(id,full_name,phone) values(new.id,new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'phone');
  insert into customers(user_id,name,phone) values(new.id,coalesce(new.raw_user_meta_data->>'full_name','Customer'),coalesce(new.raw_user_meta_data->>'phone',''));
  return new; end $$;
create trigger t_signup after insert on auth.users for each row execute function on_signup();

-- ===== Secure order creation (prices/totals computed on the server) =====
create function place_order(p_name text,p_phone text,p_address text,p_zone uuid,p_items jsonb,p_notes text default null)
returns text language plpgsql security definer set search_path=public as $$
declare v_id text; v_sub numeric:=0; v_ch numeric:=0; v_min numeric:=0; z delivery_zones; it jsonb; pr products; inv inventory; q numeric; s shop_settings;
begin
  if auth.uid() is null then raise exception 'Login required'; end if;
  if length(trim(coalesce(p_name,'')))<2 or p_phone !~ '^[6-9][0-9]{9}$' or length(trim(coalesce(p_address,'')))<10 then raise exception 'Invalid name, mobile or address'; end if;
  select * into s from shop_settings where id=1; if s.delivery_open is false then raise exception 'Orders are currently closed'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then raise exception 'Cart is empty'; end if;
  select * into z from delivery_zones where id=p_zone and enabled; if not found then raise exception 'Delivery not available in this area'; end if;
  v_id:='MD'||upper(substr(md5(gen_random_uuid()::text),1,8));
  insert into orders(id,user_id,name,phone,address,zone_id,notes,subtotal,delivery_charge,total) values(v_id,auth.uid(),trim(p_name),p_phone,trim(p_address),z.id,left(p_notes,300),0,0,0);
  for it in select * from jsonb_array_elements(p_items) loop
    q:=(it->>'qty')::numeric; select * into pr from products where id=it->>'id' and available;
    if not found or q<=0 or q>100 then raise exception 'Invalid item %',it->>'id'; end if;
    select * into inv from inventory where product_id=pr.id for update;
    if found and inv.track then if inv.stock<q then raise exception '% is out of stock',pr.name; end if; update inventory set stock=stock-q where product_id=pr.id; end if;
    insert into order_items(order_id,product_id,name,unit_price,qty) values(v_id,pr.id,pr.name,pr.price,q); v_sub:=v_sub+pr.price*q;
  end loop;
  if v_sub<z.min_order then raise exception 'Minimum order for this area is Rs %',z.min_order; end if;
  v_ch:=case when v_sub>=coalesce(s.free_delivery_above,249) then 0 else z.charge end;
  update orders set subtotal=v_sub,delivery_charge=v_ch,total=v_sub+v_ch where id=v_id;
  update customers set name=trim(p_name),phone=p_phone,address=trim(p_address) where user_id=auth.uid();
  insert into notifications(order_id,audience,channel,event,message) values(v_id,'staff','web','new_order','New order '||v_id||' - Rs '||(v_sub+v_ch)),(v_id,'staff','whatsapp','new_order','New order '||v_id);
  insert into notifications(order_id,user_id,audience,channel,event,message) values(v_id,auth.uid(),'customer','web','Order Placed','Order '||v_id||' received. Pay cash on delivery.');
  return v_id; end $$;
revoke all on function place_order from public, anon; grant execute on function place_order to authenticated;

-- ===== Status-change notifications (WhatsApp rows are sent by the Edge Function) =====
create function on_status() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if new.status is distinct from old.status then
    new.updated_at:=now();
    insert into notifications(order_id,user_id,audience,channel,event,message) values(new.id,new.user_id,'customer','web',new.status,'Order '||new.id||': '||new.status);
    if new.status in('Confirmed','Out for Delivery','Delivered','Cancelled') then
      insert into notifications(order_id,user_id,audience,channel,event,message) values(new.id,new.user_id,'customer','whatsapp',new.status,'Order '||new.id||': '||new.status);
    end if;
  end if; return new; end $$;
create trigger t_status before update of status on orders for each row execute function on_status();

-- ===== Row Level Security =====
alter table profiles enable row level security; alter table admin_users enable row level security; alter table customers enable row level security;
alter table categories enable row level security; alter table products enable row level security; alter table inventory enable row level security;
alter table shop_settings enable row level security; alter table delivery_zones enable row level security;
alter table orders enable row level security; alter table order_items enable row level security; alter table notifications enable row level security;

create policy p_prof_sel on profiles for select using(id=auth.uid() or is_staff());
create policy p_prof_upd on profiles for update using(id=auth.uid()) with check(id=auth.uid());
create policy p_adm_sel on admin_users for select using(user_id=auth.uid() or is_admin());
create policy p_adm_all on admin_users for all using(is_admin()) with check(is_admin());
create policy p_cus_sel on customers for select using(user_id=auth.uid() or is_staff());
create policy p_cus_upd on customers for update using(user_id=auth.uid()) with check(user_id=auth.uid());
create policy p_cat_sel on categories for select using(true);
create policy p_cat_w on categories for all using(is_admin()) with check(is_admin());
create policy p_prd_sel on products for select using(true);
create policy p_prd_w on products for all using(is_admin()) with check(is_admin());
create policy p_inv_sel on inventory for select using(is_staff());
create policy p_inv_upd on inventory for update using(is_staff()) with check(is_staff());
create policy p_inv_ins on inventory for insert with check(is_admin());
create policy p_set_sel on shop_settings for select using(true);
create policy p_set_w on shop_settings for all using(is_admin()) with check(is_admin());
create policy p_zone_sel on delivery_zones for select using(true);
create policy p_zone_w on delivery_zones for all using(is_admin()) with check(is_admin());
create policy p_ord_sel on orders for select using(user_id=auth.uid() or is_staff());
create policy p_ord_upd on orders for update using(is_staff()) with check(is_staff());   -- no INSERT policy: orders only via place_order()
create policy p_oi_sel on order_items for select using(is_staff() or exists(select 1 from orders o where o.id=order_id and o.user_id=auth.uid()));
create policy p_not_sel on notifications for select using(is_staff() and audience='staff' or user_id=auth.uid() and audience='customer');
create policy p_not_upd on notifications for update using(is_staff() and audience='staff' or user_id=auth.uid() and audience='customer');
-- customers/anon cannot insert/delete orders, items, notifications; service-role (Edge Function only) bypasses RLS.

-- ===== Realtime =====
alter publication supabase_realtime add table orders, notifications;

-- ===== Storage: public product images, staff-only upload =====
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('product-images','product-images',true,1048576,array['image/jpeg','image/png','image/webp']) on conflict do nothing;
create policy s_img_read on storage.objects for select using(bucket_id='product-images');
create policy s_img_w on storage.objects for all using(bucket_id='product-images' and is_admin()) with check(bucket_id='product-images' and is_admin());

-- ===== Seed: from your products.json (names & prices unchanged) =====
insert into shop_settings(id,name,address,whatsapp,phone) values(1,'Madhuvan Dairy & Ice Cream','Deepnagar Market, Mirzapur, Uttar Pradesh - 231309','919194122727','9194122727');
insert into delivery_zones(name,charge,min_order) values('Deepnagar Market (edit me)',50,0);
insert into categories(id,name,name_hi,sort) values('ice','Ice Cream','आइसक्रीम',1),('dairy','Dairy Products','डेयरी',2),('paneer','Fresh Paneer','ताज़ा पनीर',3),('matar','Fresh Matar','ताज़ा मटर',4),('water','Packaged Water','पानी',5),('drink','Cold Drinks','कोल्ड ड्रिंक',6),('tea','Tea','चाय',7);
insert into products(id,name,category_id,unit,price,sort) values
('p1','Ice Cream ₹5','ice','pc',5,1),('p2','Ice Cream ₹10','ice','pc',10,2),('p3','Ice Cream ₹25','ice','pc',25,3),('p4','Ice Cream ₹30','ice','pc',30,4),('p5','Ice Cream ₹35','ice','pc',35,5),('p6','Ice Cream ₹50','ice','pc',50,6),('p7','Ice Cream ₹60','ice','pc',60,7),('p8','Family Pack Ice Cream','ice','pc',550,8),
('p9','Fresh Matar','matar','kg',120,9),('p10','Fresh Paneer','paneer','kg',340,10),
('p11','Packaged Water ₹10','water','pc',10,11),('p12','Packaged Water ₹20','water','pc',20,12),('p13','Packaged Water ₹30','water','pc',30,13),
('p14','Cold Drink ₹20','drink','pc',20,14),('p15','Cold Drink ₹85','drink','pc',85,15),('p16','Chai','tea','pc',10,16);
insert into inventory(product_id) select id from products;

-- ===== First admin: sign up on the site first, then run with YOUR user's email =====
-- insert into admin_users(user_id,name,role) select id,'Owner','admin' from auth.users where email='YOUR_EMAIL';
