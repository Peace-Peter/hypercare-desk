# Hypercare Desk: setup guide

> **Personal setup (one user, free plans):** follow the "Hypercare Desk: launch guide from zero" doc instead of this file.
> You sign in with a link emailed by Supabase's built-in sender, so you can skip the email service (step 3 below) and
> the Anthropic key. The rest of this file describes a full team setup with paid plans.

ACED's post-go-live SAP support desk. It runs on three services:

| Service | What it does | Where |
|---|---|---|
| **Supabase** | Database, email-code sign-in, access rules, live updates | supabase.com |
| **Vercel** | Hosts the app and runs the AI Report function | vercel.com |
| **Anthropic API** | Writes the Report draft | console.anthropic.com |
| **Email service** (Resend or Brevo) | Sends the sign-in codes | resend.com or brevo.com |

Plan for about an hour the first time.

## What's in this folder

```
index.html            the app
logo.png              ACED logo
config.js             your Supabase address and public key (step 2)
api/report.js         server function that drafts the Report (keeps your AI key hidden)
supabase/schema.sql   creates the tables, ticket IDs and access rules (step 1)
supabase/members.sql  adds the people who can sign in (step 4)
```

---

## Step 1: Create the Supabase project and database

1. Sign up at supabase.com and click **New project**. Pick a region close to Lagos (for example a European one), set a database password and save it somewhere safe.
2. When the project is ready, open **SQL Editor → New query**.
3. Open `supabase/schema.sql`, copy all of it, paste it in and click **Run**. You should see "Success".

This creates:
- the ACED workspace with your five clients: Chappal, Geoplex, Gilmor, Craneburg, Hamilton
- automatic ticket IDs per module (FI-0001, MM-0001 ...)
- rules so client key users only ever see their own company's tickets, and nobody can delete tickets

## Step 2: Put your Supabase details in config.js

1. In Supabase go to **Project Settings → API** (on newer projects: **API Keys**).
2. Copy the **Project URL** and the **anon** key (newer projects call it the **publishable** key, starting `sb_publishable_`).
3. Open `config.js` and replace the two placeholder values.

These two values are meant to be public. Never paste the **service_role** or **secret** key anywhere in this project.

## Step 3: Set up sign-in emails

Supabase's built-in email sender is for testing only: it sends to your own Supabase team addresses, about 2 emails an hour. For real use, connect an email service:

1. Create a free account at **Resend** or **Brevo** and verify a sending address (ideally on ACED's domain, for example `no-reply@acedconsulting.com`; IT will need to add a DNS record).
2. In Supabase: **Authentication → Emails → SMTP Settings → Enable custom SMTP**, and paste the SMTP details from Resend or Brevo.
3. Still under **Authentication → Emails**, open the templates **Magic link** and **Confirm sign up**. In both, replace the body with something like:

   ```html
   <h2>Your Hypercare Desk sign-in code</h2>
   <p>Enter this code to sign in: <strong>{{ .Token }}</strong></p>
   <p>If you didn't ask for this, ignore this email.</p>
   ```

   Without `{{ .Token }}` people get a link instead of a code, and the app's sign-in won't work.
4. Under **Authentication → URL Configuration**, set **Site URL** to your Vercel address once you have it (step 6).

## Step 4: Add the people who can sign in

Only emails in the `members` table can get in. Anyone else sees "not set up for Hypercare Desk yet".

1. Open `supabase/members.sql`, replace the example rows with real people (emails in lowercase).
   - `director`: everything, plus can change workspace settings
   - `consultant`: dashboard, tickets, Report
   - `client`: only the client portal, only their own company's tickets. Put their company name (exactly as in the client list) in the last column.
2. Run it in **SQL Editor**. Run it again whenever you add someone.

## Step 5: Get an Anthropic API key

1. Go to console.anthropic.com, add billing, and create an API key under **API Keys**.
2. Keep it private. It goes into Vercel only (step 6), never into `config.js`.

The Report works without it: you get the standard template filled with your numbers instead of an AI draft.

## Step 6: Deploy on Vercel

**Option A, GitHub (recommended, easy to update later)**
1. Create a new private repository on GitHub and upload everything in this folder (keep the folder structure).
2. On vercel.com: **Add New → Project → Import** your repository. Framework preset: **Other**. No build command needed.
3. Before clicking Deploy, open **Environment Variables** and add:

   | Name | Value |
   |---|---|
   | `SUPABASE_URL` | your Project URL (same as in config.js) |
   | `SUPABASE_ANON_KEY` | your anon / publishable key (same as in config.js) |
   | `ANTHROPIC_API_KEY` | your Anthropic key |
   | `ANTHROPIC_MODEL` | optional, defaults to `claude-sonnet-5-5` |

4. Click **Deploy**. You get an address like `hypercare-desk.vercel.app`.

**Option B, Vercel CLI**: install Node, run `npm i -g vercel`, then `vercel` inside this folder and follow the prompts. Add the same environment variables in the Vercel dashboard, then run `vercel --prod`.

After deploying, go back to step 3.4 and set the Site URL.

## Step 7: Test it

1. Open your Vercel address and sign in with your own email (you added yourself in step 4).
2. Log a ticket, change its status, post an update. Open the app in a second browser to see it update live.
3. Sign in as a client key user (a test email you control) and check they only see their own company.
4. Open **Report → Draft update**.

## Optional: your own web address

In Vercel: **Project → Settings → Domains**, add for example `hypercare.acedconsulting.com`, and give IT the DNS record Vercel shows you.

## Changing things later

- **Clients**: Supabase **Table Editor → firms → clients**.
- **SLA targets (hours)**: same row, `sla` column, for example `{"High":24,"Medium":72,"Low":120}`.
- **App changes**: edit `index.html`, push to GitHub, and Vercel redeploys automatically.

## Before real client data goes in

- Get sign-off from ACED management or IT on using Supabase and Vercel for client ticket data.
- Ticket text may contain personal details, so Nigeria's Data Protection Act applies.
- Turn on Supabase backups if your plan includes them, or export the tickets table regularly.

## If something doesn't work

| What you see | Likely cause |
|---|---|
| "Setup not finished: add your Supabase details to config.js" | Step 2 not done, or placeholder text still in config.js |
| No email arrives | Step 3 not done (custom SMTP), or check Supabase **Authentication → Logs** |
| Email has a link, not a code | Expected on the personal setup (click the link). For codes, add `{{ .Token }}` to the email templates |
| "...is not set up for Hypercare Desk yet" | That email isn't in `members` (step 4), or it has capital letters |
| Report says "AI drafting is unavailable (server settings missing)" | Environment variables missing in Vercel; redeploy after adding them |
| Changes don't appear live | Run the line under "Live updates" in schema.sql again, or check **Database → Publications** in Supabase |
