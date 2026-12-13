-- Madhuvan patch v2 (safe to run on top of schema.sql; run once in SQL Editor)
-- Fixes: order-ID generation, Rs 249 free-delivery rule, staff management, stock restore on cancel, inventory row for new products
alter table shop_settings add column if not exists free_delivery_above numeric(10,2) default 249;
update shop_settings set free_delivery_above=249 where id=1 and free_delivery_above is null;
update delivery_zones set charge=50 where charge=0;

create or replace function place_order(p_name text,p_phone text,p_address text,p_zone uuid,p_items jsonb,p_notes text default null)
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

create or replace function on_status() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if new.status is distinct from old.status then
    new.updated_at:=now();
    if new.status='Cancelled' then
      update inventory i set stock=i.stock+oi.qty from order_items oi where oi.order_id=new.id and i.product_id=oi.product_id and i.track;
    end if;
    insert into notifications(order_id,user_id,audience,channel,event,message) values(new.id,new.user_id,'customer','web',new.status,'Order '||new.id||': '||new.status);
    if new.status in('Confirmed','Out for Delivery','Delivered','Cancelled') then
      insert into notifications(order_id,user_id,audience,channel,event,message) values(new.id,new.user_id,'customer','whatsapp',new.status,'Order '||new.id||': '||new.status);
    end if;
  end if; return new; end $$;

create or replace function t_inv() returns trigger language plpgsql security definer set search_path=public as $$
begin insert into inventory(product_id) values(new.id) on conflict do nothing; return new; end $$;
drop trigger if exists t_inv on products; create trigger t_inv after insert on products for each row execute function t_inv();

create or replace function add_staff(p_email text,p_role text default 'staff') returns void language plpgsql security definer set search_path=public as $$
declare u uuid;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if p_role not in('admin','staff') then raise exception 'Bad role'; end if;
  select id into u from auth.users where lower(email)=lower(trim(p_email));
  if u is null then raise exception 'इस email का खाता नहीं मिला - पहले साइट पर Register करें'; end if;
  insert into admin_users(user_id,name,role) values(u,split_part(p_email,'@',1),p_role) on conflict(user_id) do update set role=excluded.role,active=true;
end $$;
create or replace function list_staff() returns table(user_id uuid,email text,role text,active boolean) language sql stable security definer set search_path=public as $$
  select a.user_id,u.email::text,a.role,a.active from admin_users a join auth.users u on u.id=a.user_id where is_admin() $$;
create or replace function set_staff_active(p_user uuid,p_active boolean) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if p_user=auth.uid() then raise exception 'अपना खाता बंद नहीं कर सकते'; end if;
  update admin_users set active=p_active where user_id=p_user;
end $$;
revoke all on function add_staff, list_staff, set_staff_active from public, anon;
grant execute on function add_staff, list_staff, set_staff_active to authenticated;
