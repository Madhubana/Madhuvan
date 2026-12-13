-- Madhuvan patch v3: guest checkout (no login) + order tracking by mobile number + Order ID. Run once, after patch-v2.sql.
alter table orders alter column user_id drop not null;

create or replace function _do_order(p_uid uuid,p_name text,p_phone text,p_address text,p_zone uuid,p_items jsonb,p_notes text)
returns text language plpgsql security definer set search_path=public as $$
declare v_id text; v_sub numeric:=0; v_ch numeric:=0; v_min numeric:=0; z delivery_zones; it jsonb; pr products; inv inventory; q numeric; s shop_settings;
begin
  if length(trim(coalesce(p_name,'')))<2 or p_phone !~ '^[6-9][0-9]{9}$' or length(trim(coalesce(p_address,'')))<10 then raise exception 'Invalid name, mobile or address'; end if;
  if (select count(*) from orders where phone=p_phone and created_at>now()-interval '1 hour')>=5 then raise exception 'इस नंबर से बहुत ऑर्डर हुए, थोड़ी देर बाद कोशिश करें'; end if;
  select * into s from shop_settings where id=1; if s.delivery_open is false then raise exception 'Orders are currently closed'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then raise exception 'Cart is empty'; end if;
  select * into z from delivery_zones where id=p_zone and enabled; if not found then raise exception 'Delivery not available in this area'; end if;
  v_id:='MD'||upper(substr(md5(gen_random_uuid()::text),1,8));
  insert into orders(id,user_id,name,phone,address,zone_id,notes,subtotal,delivery_charge,total) values(v_id,p_uid,trim(p_name),p_phone,trim(p_address),z.id,left(p_notes,300),0,0,0);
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
  update customers set name=trim(p_name),phone=p_phone,address=trim(p_address) where user_id=p_uid;
  insert into notifications(order_id,audience,channel,event,message) values(v_id,'staff','web','new_order','New order '||v_id||' - Rs '||(v_sub+v_ch)),(v_id,'staff','whatsapp','new_order','New order '||v_id);
  if p_uid is not null then insert into notifications(order_id,user_id,audience,channel,event,message) values(v_id,p_uid,'customer','web','Order Placed','Order '||v_id||' received. Pay cash on delivery.'); end if;
  return v_id; end $$;
create or replace function place_order(p_name text,p_phone text,p_address text,p_zone uuid,p_items jsonb,p_notes text default null) returns text language plpgsql security definer set search_path=public as $$
begin if auth.uid() is null then raise exception 'Login required'; end if; return _do_order(auth.uid(),p_name,p_phone,p_address,p_zone,p_items,p_notes); end $$;
create or replace function place_order_guest(p_name text,p_phone text,p_address text,p_zone uuid,p_items jsonb,p_notes text default null) returns text language plpgsql security definer set search_path=public as $$
begin return _do_order(null,p_name,p_phone,p_address,p_zone,p_items,p_notes); end $$;

create or replace function track_order(p_order_id text,p_phone text) returns jsonb language sql stable security definer set search_path=public as $$
  select jsonb_build_object('id',o.id,'status',o.status,'total',o.total,'created_at',o.created_at,
    'order_items',coalesce((select jsonb_agg(jsonb_build_object('name',i.name,'qty',i.qty)) from order_items i where i.order_id=o.id),'[]'::jsonb))
  from orders o where o.id=upper(trim(p_order_id)) and o.phone=trim(p_phone) $$;

revoke all on function _do_order, place_order, place_order_guest, track_order from public, anon, authenticated;
grant execute on function place_order to authenticated;
grant execute on function place_order_guest, track_order to anon, authenticated;
