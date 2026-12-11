# Eventflo (with login) on Netlify

This version runs entirely on Netlify:

- **Netlify Identity** handles sign-in (email and password, password reset, invites).
- **Netlify Database** (serverless Postgres) stores all events, guests, RSVPs, suppliers and team access.
- **A Netlify Function** (`netlify/functions/api.mjs`) is the only thing that talks to the database. It checks who is signed in and what role they have before every read or write. Guests using RSVP links can only reach their own invitation.

There is no `config.js` and no Supabase account needed any more.

## What's new in the 11 December update (2KE feedback)

**Communication Schedule: real email**
- Emails can now really be sent through an email provider (Resend or Brevo) set up in Netlify. See **Email delivery setup** below.
- **Test mode** (the default) sends nothing. Messages are recorded as **Test mode (not sent)** and never count as sent or delivered.
- **Live** mode sends real email. Statuses are honest:
  - **Sent**: the provider accepted the email.
  - **Delivered** or **Bounced**: confirmed by the provider's own delivery reports. Use **Refresh delivery status**; it also checks automatically when you open the tab.
  - **Failed**: includes the reason, for example "No email provider is configured…". If the provider isn't set up, nothing is reported as sent.
- **Send test email** (in each message's editor, and in Administration → Email delivery) really sends the message so you can check the inbox.
- Scheduling, editing, pausing and audience selection work as before.
- The made-up "Opened" and "Clicked" figures were removed.

**Contacts: categories**
- Categories come from your data. An uploaded Excel or CSV file keeps its own category values, including new ones like "Delegate".
- A contact with no category is **Uncategorised**. Nobody is assumed to be a Customer or a Speaker.
- Filters list every category actually in use.
- Contacts that were already saved keep their current category. If someone (for example Tony Acciarito) is wrongly marked as a Speaker, either:
  - change them in Contacts → Edit, or
  - re-upload the original file with its category column mapped. Matching contacts are then updated.

**Cost Tracker (initial version)**
- Overall Budget, Approved Budget, Total Estimated Costs, Total Actual Costs and Remaining Budget (approved budget, or overall if there isn't one, minus actual costs).
- Each expense has a category, description, linked supplier, estimated and actual cost, approval status (Pending, Approved or Not approved) and notes.
- Includes a by-category summary and cost notes.
- Categories are the Supplier categories plus Accommodation and Other.
- Everything is saved on the event itself.

**Guests | Attendees: removing guests**
- Remove one guest from their guest record (**Remove from event**).
- Remove several: tick them in the table, then **Remove from event**.
- **Remove uploaded list**: pick the file and only the guests added by that upload are removed. Uploads made before this update are grouped by upload time.
- Every removal asks first and says how many guests it affects. Contact records are kept, and other events are not touched.

**Registration / RSVP form**
- Fixed: the public registration link didn't save guests for events with several sessions or plus-ones. The "Your attendance" section was missing, so the form could never be submitted. Phone and desktop now use the same registration process, and the guest appears in Guests | Attendees straight away.
- Fixed: **Submit** in the RSVP form preview now saves a real guest through the same registration process, labelled **Test**, so you can check the whole flow. Remove test guests afterwards.
- Guest forms keep what the guest typed if the page refreshes in the background. Error messages scroll into view on phones.
- **Check in** is now **Event check-in (attendance)**, with an explanation on screen:
  - it records who actually attended, with the date and time;
  - it is not hotel check-in;
  - accepting an RSVP never counts as attending.

**RSVP confirmation page** (EventFlo Contact Clarification document)
- The heading is now "Thank you. Your RSVP has been confirmed." The sentence "We look forward to hosting you." was removed, including from events saved earlier.
- Two separate contact cards replace the old "Contact" and "Questions?" lines:
  - **Event Organizer**: the event's own contact (name, phone and email). Set it on the event's **Edit** page under **Event contact**. Existing events start with the company's support contact.
  - **Event Support**: the admin contact (name and email). Set it in **Administration → Event Support contact**. Until you set one, the event's RSVP coordinator is shown.
- The QR code, Add to calendar, Update my RSVP and Cancel attendance work as before.

**Suppliers**
- New categories: **Restaurant**, **Transfer** and **Production**.
- Each category has a short description, so Production (printing, artwork production, signage) and Promotional (branded merchandise and giveaways) are clearly separate.

### Email delivery setup
1. Create an account with **Resend** (resend.com) or **Brevo** (brevo.com). Verify the sender you'll send from: Resend asks you to verify a domain, Brevo can verify a single sender address. Then create an API key.
2. In Netlify, open the site → **Site configuration → Environment variables** and add:
   - `RESEND_API_KEY` (or `BREVO_API_KEY`)
   - `EMAIL_FROM`, for example `Eventflo <events@yourdomain.com>`, using the verified sender
   - **No-login version only:** `EMAIL_ACCESS_CODE`, a private code of your choice. Enter the same code in Eventflo under Administration → Email delivery. It's stored in that browser only, and stops strangers from using your site to send email.
3. Redeploy. The email function (`netlify/functions/email.mjs`) is only deployed from **Git or the Netlify CLI**. A drag-and-drop deploy uploads the web page only.
4. In Eventflo, go to **Administration → Email delivery** and:
   - select **Check connection**;
   - select **Send test email**;
   - once the test arrives, switch to **Live**.

In the with-login version, only administrators and event managers can send. Confirmations triggered by guests are queued and sent from any open staff session within about 20 seconds. If nobody has Eventflo open, they wait until someone does.

### Database update
This release adds the migration `20261211000000_eventflo_email_contacts` (functions only, no data changes). Netlify applies it automatically on the next deploy. Upload the whole `netlify` folder and `public/index.html`.

### Note for the no-login version
The no-login version keeps all data in the browser it is used in. A guest who opens an RSVP or registration link on their own phone or computer can't see that data, so their response can't reach your guest list. Use the with-login version (Netlify Database) for real guest links on other devices. The no-login version is fine for trying the forms on the same computer, including the phone view.

## What's new in the 9 December update

**Overview (new home page)**
- New "Overview" page: four counts (Completed, Active, Draft, Total) that open the filtered events list, Events per Company with company logo and event count, Recent Events, a "View all events" link and a "+ Create Event" button. The workflow subheading has been removed.
- Companies can now have a logo (Clients → edit company → Logo).

**Navigation and layout**
- Sidebar order: Overview, Events, RSVP Management, Survey Management, Clients, Reports, Administration. Contacts opens from each company on the Clients page.
- A back arrow appears on internally opened pages: event pages, event form, RSVP report, contacts and survey pages.
- Section subheadings have been removed. Row actions use small icon buttons with tooltips.

**Events**
- List or Calendar view. The calendar is a month grid with previous, next and today, and a "+N more" link on busy days.

**Clients**
- Add Client and Add Company buttons were removed from the page header. Client contacts are listed one per line under each company, each with an edit icon. Add a client with the + icon on the company row. Add a company from Administration → Companies and senders.

**Guests**
- Designation, Division and Country filters.
- A "Download CSV/Excel" button sits beside "Upload CSV/Excel". It downloads the guests currently shown. Excel output needs internet access, and the download falls back to CSV without it.
- New guest fields: Department, Division and Country (plus Mobile and Designation on Add guest).

**CSV/Excel import**
- Columns are matched automatically. If the file has no email column, a warning explains the problem and lets you upload a different file, instead of asking you to map Email.
- Mapping order: Title, Full name, First name, Last name, Email, Mobile, Organisation, Department, Division, Country, Job title, Guest category, Tags, Internal notes.
- "Surname" is now "Last name" and "Specialty or department" is now "Department". "Contact name" was removed from mapping.

**RSVP form**
- One field per line in the builder, the live form and the preview.
- The event card no longer overlaps the banner.
- The footer now reads "Questions? Contact {RSVP coordinator} at {email}", using the event's RSVP coordinator and falling back to the company sender.

**Suppliers**
- Three columns: categories, then that category's suppliers (on this event and in the supplier list), then the details form. Duplicate suppliers are detected.

**Communication Schedule**
- The schedule is a lined table with Edit and Send icons.
- The intro text and the footnote have been removed.
- The PAX value now sits closer to its label.
- Nothing is ever sent automatically by opening or editing a message.

**Survey Management (new)**
- The page has search, Company, Client and Event filters, Download Report and Create Survey.
- The table shows Survey Name, Event Name, Company, Client, Date Created, Total Guest, Responses, Response Rate, Status and Action.
- Workflow: Create → add questions → Preview (desktop and mobile) → Publish → collect responses → Results → Download.
  - There are 8 question types: single choice, multiple choice, dropdown, rating, yes/no, short text, long text and date.
  - Questions can be required, reordered, duplicated or removed.
  - Surveys can have start and end dates, and be open to anyone with the link or only to guests using their personal link.
- Publishing does not send any emails. Share the survey link yourself, or add `{{survey_link}}` to a message and send it from the Communication Schedule.
- Each personal guest link accepts one response.
- Editing a live survey that already has responses creates a new version. Earlier answers are kept.
- The report shows response counts, a chart or average per question, text answers and individual responses. CSV downloads are available per survey and for all filtered surveys.

Existing data is kept: nothing in this update deletes or rewrites existing clients, contacts, events, guests or messages.

**Database update:** this release adds the migration `20261209000000_eventflo_surveys` (guest survey functions). Netlify applies it automatically on the next deploy, and it only adds functions — no tables or data are changed. Upload the whole `netlify` folder and `public/index.html` when updating.

## Important: this version can't be deployed by drag and drop

The database and the server function need Netlify to **build** the project (install the `@netlify/database` package, bundle the function, and set up the database). Drag-and-drop deploys skip that step, so the app would load but couldn't sign in or save anything.

Use **Option A (GitHub, recommended)** or **Option B (Netlify CLI)** below. Once connected to GitHub, every update is just uploading changed files to GitHub; Netlify redeploys automatically.

You need a Netlify team on a **credit-based plan** (all new Netlify accounts are). Netlify Database is only available on those plans.

## Folder contents

```
public/                         the website (index.html, assets, security headers)
netlify/functions/api.mjs       the secure API function
netlify/database/migrations/    the database tables and guest functions (applied automatically)
netlify.toml                    tells Netlify where everything is
package.json                    lists the one package the function needs
```

## Option A: Deploy from GitHub (recommended, no coding tools needed)

### Step 1: Put the project on GitHub

1. Sign in at https://github.com (create a free account if needed).
2. Click **+** (top right) → **New repository**. Name it `eventflo`, choose **Private**, and click **Create repository**.
3. On the new repository page, click **uploading an existing file**.
4. Open the unzipped `eventflo-netlify` folder on your computer, select **everything inside it** (`public`, `netlify`, `netlify.toml`, `package.json`, `README.md`) and drag it onto the GitHub page. Make sure the `public` and `netlify` folders upload with their contents.
5. Click **Commit changes**.

### Step 2: Connect your Netlify site to GitHub

On your existing test site:

1. In Netlify, open the site, then go to **Project configuration → Build & deploy → Continuous deployment**.
2. Click **Link repository** (or **Link to Git**), choose **GitHub**, authorise Netlify, and pick the `eventflo` repository.
3. Netlify reads `netlify.toml`, so leave the build settings as they are (publish directory `public`, no build command). Click **Deploy**.

Prefer a fresh site? Use **Add new project → Import an existing project → GitHub** instead.

### Step 3: Turn on Netlify Identity

1. In the site, go to **Project configuration → Identity** and click **Enable Identity**.
2. Under **Registration**, choose:
   - **Open** (simplest): anyone can create an account, but Eventflo only lets in people an administrator has added to the team. Everyone else sees "No access yet".
   - **Invite only** (tighter): only people you invite from the Netlify **Identity** tab can create accounts. Add them to the team in Eventflo as well.
3. Leave **email confirmation** on (the default). Netlify emails a confirmation link, which opens Eventflo and signs the person in.

### Step 4: Check the deploy

1. Go to **Deploys** and open the latest deploy. The log should show the function being bundled and the database migration `20261105000000_eventflo_init` being applied (and `20261209000000_eventflo_surveys` after this update).
2. If the deploy finished before Identity was enabled, that's fine; no redeploy is needed for Identity.
3. You can view the data any time under **Data & Storage → Database**.

### Step 5: Create the administrator account (do this straight away)

1. Open the site and choose **New team member? Create an account**.
2. **The first person to sign in becomes the administrator**, so do this before sharing the link.
3. Confirm your email using the link Netlify sends, then sign in with your email as the **Username**.
4. Choose **Load demo workspace** to explore, or **Start an empty workspace**.

### Adding your team

1. In Eventflo go to **Administration → Team and permissions → Add team member**, and enter their work email and role.
2. Send them the site link. They create an account with the same email (or accept your Netlify invite if you chose *Invite only*).

### Updating later

Upload the changed files to the same places in your GitHub repository (**Add file → Upload files**) and commit. Netlify redeploys automatically and keeps your data.

## Option B: Deploy with the Netlify CLI

If you're comfortable with a terminal (Node.js 20 or newer installed):

```bash
cd eventflo-netlify
npm install
npx netlify login
npx netlify link          # choose your existing test site
npx netlify deploy --build --prod
```

Then follow Steps 3 to 5 above.

## How access is protected

- Every staff request carries a Netlify Identity token. The function checks it, then looks up the person's role in the `ems_members` table.
- Administrators manage everything; event managers and check-in staff can make changes; client viewers can only read. Someone not on the team can't read or change anything, and nobody except an administrator can change team access.
- Guests never sign in and never see other guests. Their personal link only returns their own invitation and the event's public details. RSVPs are checked on the server, including capacity, with the event record locked during each save so the last place can't be taken twice.

## Good to know

- **Email to guests:** test mode by default (nothing is sent). Live sending needs an email provider; see "Email delivery setup". Netlify Identity separately sends account emails (confirm, password reset, invites).
- **Live updates** between team members use a quick check every 10 seconds while the app is open.
- **Remember me** keeps you signed in after closing the browser. Without it, you're signed out when the browser closes.
- Netlify Database usage counts towards your Netlify credits. You can set the database to sleep when inactive under **Data & Storage → Database**.
- Back up regularly with **Administration → Download backup**. To move data from the no-login version, use **Restore from backup** here.

## Troubleshooting: "The environment has not been configured to use Netlify Database"

Fixed in the 9 December (evening) release: the API function now uses Netlify's current function format, which receives the database connection automatically. To apply the fix, replace `netlify/functions/api.mjs` in GitHub with the one in this package and let Netlify redeploy.

If you still see it after redeploying:
1. In Netlify, open your site and go to **Database**. A database should be listed. If not, check that `package.json` (which lists `@netlify/database`) is in the root of your GitHub repository, then trigger a new deploy: **Deploys → Trigger deploy → Clear cache and deploy site**.
2. Open the latest deploy log and check that it says the migrations were applied.
3. Check the site isn't being deployed by drag and drop. It must deploy from GitHub or the Netlify CLI.
