// Sends WhatsApp Cloud API template messages for rows inserted in `notifications` (channel='whatsapp').
// Secrets live only in Supabase (never in index.html). See DEPLOY.md.
import { createClient } from 'npm:@supabase/supabase-js@2';
const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
const HI: Record<string,string> = { new_order:'नया ऑर्डर मिला','Order Placed':'ऑर्डर मिला',Confirmed:'कन्फर्म हो गया','Out for Delivery':'रास्ते में है',Delivered:'डिलीवर हो गया',Cancelled:'रद्द हो गया' };
Deno.serve(async (req) => {
  if (req.headers.get('x-webhook-secret') !== Deno.env.get('WEBHOOK_SECRET')) return new Response('forbidden', { status: 403 });
  const { record: n } = await req.json();
  if (!n || n.channel !== 'whatsapp' || n.status !== 'pending') return new Response('skip');
  const { data: o } = await sb.from('orders').select('id,phone,total').eq('id', n.order_id).single();
  if (!o) return new Response('no order');
  const to = n.audience === 'staff' ? Deno.env.get('SHOP_WHATSAPP')! : '91' + o.phone;
  const r = await fetch(`https://graph.facebook.com/v20.0/${Deno.env.get('WA_PHONE_NUMBER_ID')}/messages`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${Deno.env.get('WA_TOKEN')}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ messaging_product: 'whatsapp', to, type: 'template', template: {
      name: Deno.env.get('WA_TEMPLATE') ?? 'order_update', language: { code: Deno.env.get('WA_LANG') ?? 'hi' },
      components: [{ type: 'body', parameters: [o.id, HI[n.event] ?? n.event, String(o.total)].map((text) => ({ type: 'text', text })) }] } }),
  });
  await sb.from('notifications').update({ status: r.ok ? 'sent' : 'failed' }).eq('id', n.id);
  return new Response(r.ok ? 'sent' : await r.text(), { status: r.ok ? 200 : 502 });
});
