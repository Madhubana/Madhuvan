# Madhuvan – Deploy, Config & Testing

## 1. Database (Supabase → SQL Editor)
- Fresh project: run `supabase/schema.sql`, then `supabase/patch-v2.sql`.
- Already ran schema.sql: run only `supabase/patch-v2.sql` (once).
- Then run `supabase/patch-v3-guest.sql` (guest checkout + tracking; customers need no login).
- Sign up on the site, then make yourself admin:
  `insert into admin_users(user_id,name,role) select id,'Owner','admin' from auth.users where email='YOUR_EMAIL';`
- Later staff: site → ⚙️ → 👥 Staff (they must register first).

## 2. Website (GitHub Pages)
Repo root must hold `index.html`, `logo.jpg`, `products.json`. Settings → Pages → main / (root).
`index.html` top: `CFG` = Project URL + publishable key (public by design). Never put service_role/secret keys there.
Supabase → Authentication → URL Configuration: Site URL `https://madhubana.github.io/Madhuvan/`.

## 3. WhatsApp (optional, needs Meta setup)
1. Meta WhatsApp Business Cloud API: get Phone Number ID + permanent access token.
2. Create an approved **template** named `order_update` (language Hindi) with body:
   `Madhuvan Dairy: ऑर्डर {{1}} – {{2}}। कुल ₹{{3}} (Cash on Delivery)।`
   (Business-initiated messages must use approved templates.)
3. Supabase CLI: `supabase functions deploy whatsapp-notify --no-verify-jwt`
4. Secrets: `supabase secrets set WA_TOKEN=... WA_PHONE_NUMBER_ID=... SHOP_WHATSAPP=919194122727 WEBHOOK_SECRET=<long random>`
5. Dashboard → Database → Webhooks → new: table `notifications`, event INSERT, HTTP POST to the function URL, header `x-webhook-secret: <same WEBHOOK_SECRET>`.
Without this, the site still works; in-site alerts and order tracking are unaffected.

## 4. Backup
Supabase → Database → Backups (daily on paid plans). On free plan, weekly: Admin → CSV export, and `supabase db dump`. Keep `backup-original/`.

## 5. Test checklist
1. Open site → no "Demo mode" notice; 16 products load.
2. Without logging in: add items, fill name/mobile/address, order. Save the Order ID; open 📦 → track with mobile + Order ID.
3. Cart ₹40 → delivery ₹50; cart ₹250 → FREE. Order id appears (MD########), status "Order Placed".
4. ⚙️ shows the order (alert appears live); change status → customer's 📦 page updates live.
5. Staff account: can change status/stock, cannot edit price (fields disabled; DB refuses).
6. Customer A cannot see customer B's orders. Logged-out user cannot place an order.
7. Cancel an order with tracked stock → stock returns.
