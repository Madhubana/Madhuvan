-- Run ONCE if you already ran schema.sql: Rs 50 delivery below Rs 249, FREE at Rs 249 or more
alter table shop_settings add column if not exists free_delivery_above numeric(10,2) default 249;
update shop_settings set free_delivery_above=249 where id=1;
update delivery_zones set charge=50;

create or replace function place_order(p_name text,p_phone text,p_address text,p_zone uuid,p_items jsonb,p_notes text default null)
returns text language plpgsql security definer set search_path=public as $$
declare v_id text; v_sub numeric:=0; v_ch numeric:=0; v_min numeric:=0; z delivery_zones; it jsonb; pr products; inv inventory; q numeric; s shop_settings;
begin
  if auth.uid() is null then raise exception 'Login required'; end if;
  if length(trim(coalesce(p_name,'')))<2 or p_phone !~ '^[6-9][0-9]{9}$' or length(trim(coalesce(p_address,'')))<10 then raise exception 'Invalid name, mobile or address'; end if;
  select * into s from shop_settings where id=1; if s.delivery_open is false then raise exception 'Orders are currently closed'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then raise exception 'Cart is empty'; end if;
  select * into z from delivery_zones where id=p_zone and enabled; if not found then raise exception 'Delivery not available in this area'; end if;
  v_id:='MD'||upper(substr(encode(gen_random_bytes(5),'hex'),1,8));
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
revoke all on function place_order from public, anon;
grant execute on function place_order to authenticated;
