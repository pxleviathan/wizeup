# WizeUp Unified Pro Entitlement Architecture Audit
**Document Identifier:** `docs/research/unified-pro-entitlement-architecture-audit.md`  
**Date of Audit:** November 11, 2026  
**Auditor:** Antigravity Research Agent  
**Status:** Complete Architectural Investigation (Pre-Implementation)

---

## 1. Executive Summary

This investigation analyzes how Pro subscriptions, promotional entitlements, administrative access grants, RevenueCat synchronization, PostgreSQL entitlement records, and Flutter subscription state currently operate across the entire WizeUp ecosystem.

### Key Discoveries & Architectural Gaps
1. **The Admin Dashboard "Silent Revert" Trap:**
   The Next.js admin dashboard ([`wizeup_admin`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/app/(dashboard)/users/actions.ts#L40-L45)) attempts to grant Pro access by updating `public.profiles.is_pro` using an authenticated Supabase client (`@/lib/supabase/server`). However, the database trigger [`protect_pro_status()`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261102000000_pro_subscription_hardening.sql#L9-L21) enforces:
   ```sql
   IF auth.role() IN ('authenticated', 'anon') THEN
     NEW.is_pro = OLD.is_pro;
     NEW.pro_expires_at = OLD.pro_expires_at;
   END IF;
   ```
   Because admin sessions still have `auth.role() = 'authenticated'`, PostgreSQL **silently rejects the mutation** without throwing an error. The admin UI displays a success toast, but the database state remains unchanged. Furthermore, the admin action touches neither `public.user_entitlements`, nor RevenueCat, nor push notifications.

2. **RevenueCat Dashboard Grant Webhook Dropout:**
   When an operator manually grants a promotional entitlement via the RevenueCat Dashboard, RevenueCat delivers a webhook payload with `event.type = 'NON_RENEWING_PURCHASE'` (`store: 'PROMOTIONAL'`). The Supabase Edge Function ([`revenuecat_webhook/index.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/functions/revenuecat_webhook/index.ts#L42-L63)) does **not** handle `'NON_RENEWING_PURCHASE'`. Consequently, the webhook executes with a 200 OK status but silently skips updating PostgreSQL `profiles`.

3. **Client-Side Entitlement Asymmetry:**
   The Flutter client ([`subscription_provider.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/providers/subscription_provider.dart#L25)) computes effective access as `_storePro || profilePro`. If a user is granted Pro in RevenueCat, the mobile SDK evaluates `_storePro = true` immediately, unlocking all client-side Pro features, even though the backend database (`profiles.is_pro`) remains `false`. Conversely, if granted Pro via a database partner code, `profilePro = true`, but RevenueCat's Customer Center reports "No Active Subscription."

4. **Entitlement Isolation & Cascading Revocation Hazard:**
   The Supabase webhook and the hourly `pg_cron` job [`sweep_expired_pro_subscriptions()`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261102000000_pro_subscription_hardening.sql#L24-L37) operate solely on `public.profiles`. They do **not** consult `public.user_entitlements`. If a user holds an active 1-year partner code entitlement but an earlier 7-day mobile store trial expires, the RevenueCat `EXPIRATION` event or the hourly cron sweep sets `profiles.is_pro = false` and `profiles.pro_expires_at = null`, prematurely wiping out the partner grant.

5. **Multi-Tenant Constraint Collision in `user_entitlements`:**
   In migration [`20261105000000_partner_program_and_entitlements.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261105000000_partner_program_and_entitlements.sql#L139), the uniqueness constraint on `user_entitlements` is defined as:
   ```sql
   CONSTRAINT uq_user_source_reference UNIQUE (source_type, source_reference_id)
   ```
   It **omits `user_id`**. The backend service ([`entitlements.service.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/entitlements/entitlements.service.ts#L125)) hardcodes `source_reference_id = 'store_subscription'`. Thus, when User B syncs a store subscription, their `ON CONFLICT (source_type, source_reference_id) DO UPDATE` query overwrites User A's entitlement record.

---

## 2. Repository and Component Inventory

The WizeUp platform is organized as a multi-package ecosystem within `/home/ifeanyi/dev/WizeUp`:

```
/home/ifeanyi/dev/WizeUp
├── wizeup_mobile/       # Flutter application, Supabase configuration, Edge Functions, SQL migrations
├── wizeup_backend/      # Fastify / TypeScript Node.js backend (Core API, business logic, EntitlementsService)
├── wizeup_admin/        # Next.js 15 Admin Dashboard (User management, partner approvals, notifications)
├── wizeup_web/          # Vite / React Partner Portal (Lesson-center self-service, wholesale orders)
└── designs/             # UI/UX design collateral
```

### Component Ownership & Boundaries

| Component | Technology | Primary Responsibilities | Direct Dependencies |
| :--- | :--- | :--- | :--- |
| **Flutter Mobile App** | Flutter 3.10+, Riverpod 3.2, `purchases_flutter` 9.0 | Client UI, native in-app purchases, local feature gating, AdMob banner suppression. | RevenueCat SDK, Supabase Flutter, Backend API (`/api/v1`) |
| **Backend API** | Node.js, Fastify 4, TypeScript, `pg.Pool`, Zod | Authoritative business logic, activation codes, database connection pooling, user profile APIs. | Supabase PostgreSQL (direct TCP via `DATABASE_URL`), RevenueCat REST API, FCM |
| **Supabase PostgreSQL** | Postgres 17, `pg_cron`, RLS | Auth, table storage (`profiles`, `user_entitlements`, `user_devices`), triggers, cron sweeps. | Supabase Auth, PostgreSQL Extensions |
| **Supabase Edge Functions** | Deno TypeScript (`revenuecat_webhook`) | Ingest store purchase events from RevenueCat webhooks. | Supabase Service Role API |
| **Admin Dashboard** | Next.js 15 (App Router), Tailwind, Server Actions | Platform operations, user inspection, manual grants, partner oversight. | Supabase SSR (`@supabase/ssr`), Backend API (`INTERNAL_BACKEND_URL`) |
| **Partner Web Portal** | Vite, React 19 | Partner registration, wholesale batch code orders, center profile. | Supabase Auth, Backend API |

---

## 3. High-Level Architecture Diagram

```mermaid
flowchart TD
    subgraph ClientLayer["Clients & Frontends"]
        Flutter["Flutter Mobile App\n(purchases_flutter + Riverpod)"]
        AdminUI["WizeUp Admin Dashboard\n(Next.js 15)"]
        PartnerUI["Partner Portal\n(Vite/React)"]
    end

    subgraph ExternalServices["External Infrastructure"]
        RC["RevenueCat\n(StoreKit / Google Play Engine)"]
        FCM["Firebase Cloud Messaging\n(FCM v1 HTTP API)"]
        AppStores["Apple App Store / Google Play"]
    end

    subgraph ServerLayer["Backend & Serverless Layer"]
        Fastify["WizeUp Backend API\n(Fastify / EntitlementsService)"]
        RCWebhook["Supabase Edge Function\n(revenuecat_webhook)"]
    end

    subgraph DataLayer["Supabase PostgreSQL 17"]
        ProfilesTable[("public.profiles\n(is_pro, pro_expires_at, rc_last_event_at)")]
        EntitlementsTable[("public.user_entitlements\n(source_type, source_reference_id, expires_at)")]
        DevicesTable[("public.user_devices\n(push_token, is_active)")]
        CronSweep["pg_cron: sweep-expired-pro-subscriptions"]
    end

    %% Client flows
    Flutter -->|In-App Purchase| AppStores
    AppStores -->|Store Receipt| RC
    RC -->|CustomerInfo Stream| Flutter
    Flutter -->|REST API /me/profile| Fastify
    Flutter -->|Device Push Token| Fastify
    AdminUI -->|fetchBackendApi (Admin JWT)| Fastify
    AdminUI -.->|Bypassed Direct Supabase Call\n(BLOCKED BY TRIGGER)| ProfilesTable
    PartnerUI -->|Partner API| Fastify

    %% External integration flows
    RC -->|Webhook HTTP POST| RCWebhook
    Fastify -->|GET /v1/subscribers/{id}| RC
    Fastify -->|FCM Push Payload| FCM
    FCM -->|Silent / Alert Push| Flutter

    %% Database interactions
    RCWebhook -->|Bypasses RLS (Service Key)| ProfilesTable
    Fastify -->|Direct TCP (dbPool postgres role)| ProfilesTable
    Fastify -->|Direct TCP (dbPool postgres role)| EntitlementsTable
    Fastify -->|Store / Retrieve Tokens| DevicesTable
    CronSweep -->|Hourly UPDATE is_pro=false| ProfilesTable
```

---

## 4. RevenueCat Integration Investigation

### 4.1 Client SDK Configuration & Initialization
- **Source File:** [`wizeup_mobile/lib/core/services/revenuecat_service.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/services/revenuecat_service.dart#L1-L70)
- **SDK Version:** `purchases_flutter: ^9.0.0`, `purchases_ui_flutter: ^9.0.0` ([`pubspec.yaml`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/pubspec.yaml#L55-L56)).
- **API Keys & Separation:**
  - Android: `goog_ayklqUJqdPNjwHLHPjDGnSJFCMQ` (Hardcoded in source, L10).
  - iOS: `test_MfIMCqgEaIbGoXwfqHGLEDiYyPz` (Hardcoded in source, L8-9).
  - *Risk:* No dynamic runtime configuration or flavor separation between staging and production environments.
- **Entitlement Identifier:** `static const String entitlementId = 'WizeUp Pro';` (L12). Matches the identifier expected across all services.

### 4.2 User Identity, Login & Logout Lifecycle
- **Identity Synchronization:**
  In [`RevenueCatService.initialize()`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/services/revenuecat_service.dart#L30-L43):
  ```dart
  Supabase.instance.client.auth.onAuthStateChange.listen((data) {
    final AuthChangeEvent event = data.event;
    final Session? session = data.session;
    if (event == AuthChangeEvent.signedIn || event == AuthChangeEvent.initialSession) {
      if (session != null && session.user.id.isNotEmpty) {
        login(session.user.id);
      }
    } else if (event == AuthChangeEvent.signedOut) {
      logout();
    }
  });
  ```
- **Login Behavior:** Calls `Purchases.logIn(userId)` with the Supabase Auth UUID. RevenueCat aliases the pre-existing anonymous ID (`$RCAnonymousID:...`) to this UUID and returns the merged `CustomerInfo`.
- **Logout Behavior:** Calls `Purchases.logOut()`. RevenueCat resets the SDK to a new anonymous user ID.
- **Identified Edge Case (Account Switching):**
  When User A logs out and User B logs in, `Purchases.logOut()` generates an anonymous user before `Purchases.logIn(UserB)` is called. If the app is offline during logout, `Purchases.logOut()` throws an uncaught error (caught by `catch(e)` and logged), leaving the previous customer credentials cached in memory.

### 4.3 In-App Purchase and Restore Flows
- **Offerings & Paywall:** In [`custom_paywall_modal.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/widgets/custom_paywall_modal.dart#L45-L65), `Purchases.getOfferings()` retrieves the current offering. Tapping purchase invokes `Purchases.purchasePackage(package)`.
- **Post-Purchase Reconciliation:** Upon successful purchase, the modal triggers:
  ```dart
  ref.read(userProfileProvider.notifier).syncSubscription();
  ```
  This calls `POST /api/v1/users/me/sync-subscription` on the backend, which queries the RevenueCat REST API and updates the local profile state.
- **Restore Purchases:** Handled in [`custom_paywall_modal.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/widgets/custom_paywall_modal.dart#L116-L136) via `Purchases.restorePurchases()`, followed by the same `syncSubscription()` call.
- **Customer Center:** Exposed via [`RevenueCatUI.presentCustomerCenter()`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/profile/presentation/subscription_plan_screen.dart#L183). Displays active store subscriptions and self-service cancellation options.

### 4.4 External RevenueCat REST API Capabilities
The backend environment configuration ([`wizeup_backend/src/config/env.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/config/env.ts#L28)) provides `REVENUECAT_SECRET_KEY`.

#### Existing API Usage
- [`wizeup_backend/src/modules/users/users.service.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/users/users.service.ts#L494-L526):
  - **Endpoint:** `GET https://api.revenuecat.com/v1/subscribers/{userId}`
  - **Headers:** `Authorization: Bearer ${REVENUECAT_SECRET_KEY}`
  - **Function:** Reads subscriber entitlements directly from RevenueCat and parses `subscriber.entitlements['WizeUp Pro']`.

#### Verified External REST API Endpoints for Administrative Management
To support dashboard grants and revocations, RevenueCat v1 provides the following endpoints:

1. **Grant Promotional Entitlement:**
   - **Endpoint:** `POST https://api.revenuecat.com/v1/subscribers/{app_user_id}/entitlements/{entitlement_identifier}/promotional`
   - **Headers:** `Authorization: Bearer <SECRET_KEY>`, `Content-Type: application/json`
   - **Body Options:**
     - Fixed duration: `{"duration": "daily" | "weekly" | "monthly" | "two_month" | "three_month" | "six_month" | "annual" | "lifetime"}`
     - Exact timestamp: `{"end_time_ms": 1771281961210}`
   - **Response:** `201 Created` with the updated `subscriber` object.
   - **Webhook Triggered:** RevenueCat fires a `NON_RENEWING_PURCHASE` event (`store: 'PROMOTIONAL'`).

2. **Revoke Promotional Entitlements:**
   - **Endpoint:** `POST https://api.revenuecat.com/v1/subscribers/{app_user_id}/entitlements/{entitlement_identifier}/revoke_promotionals`
   - **Headers:** `Authorization: Bearer <SECRET_KEY>`, `Content-Type: application/json`
   - **Response:** `200 OK` with the updated `subscriber` object.
   - **Webhook Triggered:** RevenueCat fires a `REVOCATION` event.

---

## 5. Webhook Event Handling Matrix

The webhook is deployed as a Supabase Edge Function in [`wizeup_mobile/supabase/functions/revenuecat_webhook/index.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/functions/revenuecat_webhook/index.ts).

### 5.1 Webhook Implementation Architecture
- **Authentication:** Validates incoming `Authorization: Bearer ${RC_WEBHOOK_SECRET}` header (L5-13).
- **Target Entitlement Filter:** `PRO_ENTITLEMENT_ID = 'WizeUp Pro'` (L34). Checks whether `event.entitlement_ids` or `event.entitlement_id` contains `'WizeUp Pro'` (L35-37).
- **Idempotency Check:** Compares `event.event_timestamp_ms` against `existingProfile.rc_last_event_at`. If an incoming event is older than the last processed timestamp, it responds with `200 OK` and `{ success: true, ignored: 'stale_event' }` (L73-80).
- **Database Modification:** Executes directly against `public.profiles` using the Supabase Service Role key (L82-98).

### 5.2 Event Processing Matrix

| Event Type | Trigger in RevenueCat | Handled in Function? | Code Path / Action | Affected DB Records | Resulting State Correctness & Known Inconsistencies |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`INITIAL_PURCHASE`** | First paid store subscription | **Yes** (L43) | `isPro = true`, `shouldUpdate = true` | `profiles.is_pro = true`<br>`profiles.pro_expires_at = expiration`<br>`profiles.rc_last_event_at = ts` | **Correct for Store.** Does not update `user_entitlements`. |
| **`RENEWAL`** | Successful periodic renewal | **Yes** (L44) | `isPro = true`, `shouldUpdate = true` | `profiles.is_pro = true`<br>`profiles.pro_expires_at = new_expiration` | **Correct for Store.** Does not update `user_entitlements`. |
| **`UNCANCELLATION`** | User re-enables auto-renew | **Yes** (L45) | `isPro = true`, `shouldUpdate = true` | `profiles.is_pro = true` | **Correct.** |
| **`NON_RENEWING_PURCHASE`** | Consumables, non-renewing products, & **Dashboard Promotional Grants** | **NO (Skipped)** | Falls through `switch`. `shouldUpdate` remains `false`. | **None.** Returns `200 OK` without touching the DB. | **DEFECT.** Promotional grants issued via the RC Dashboard or REST API fail to activate in PostgreSQL. |
| **`EXPIRATION`** | Subscription or promotional grant period ends | **Yes** (L51) | `isPro = false`, `shouldUpdate = true` | `profiles.is_pro = false`<br>`profiles.pro_expires_at = null` | **HAZARD.** Overwrites `profiles.is_pro = false` even if the user has an active `partner_code` or `admin_grant` in `user_entitlements`. |
| **`REVOCATION`** | Apple/Google refund or RC promotional revocation | **Yes** (L52) | `isPro = false`, `shouldUpdate = true` | `profiles.is_pro = false`<br>`profiles.pro_expires_at = null` | **HAZARD.** Same as `EXPIRATION`: unconditionally clears `profiles.is_pro`. |
| **`PRODUCT_CHANGE`** | Upgrade/downgrade between tiers | **Yes** (L58) | `shouldUpdate = true`<br>`isPro = isTargetEntitlement` | Updates `profiles.is_pro` based on target entitlement | **Correct.** |
| **`CANCELLATION`** | Auto-renew turned off (still active until period ends) | **NO (Ignored)** | Falls through `switch`. | **None.** | **Intentional.** User retains Pro until `EXPIRATION` fires. |
| **`BILLING_ISSUE`** | Payment failed, in grace period | **NO (Ignored)** | Falls through `switch`. | **None.** | **Acceptable.** User retains access during grace period until `EXPIRATION`. |
| **`TRANSFER`** | Entitlement moved to another user | **NO (Ignored)** | Falls through `switch`. | **None.** | **GAP.** Transferee receives access on device, but database profiles are not adjusted. |
| **`SUBSCRIBER_ALIAS`** | User identity merged | **NO (Ignored)** | Falls through `switch`. | **None.** | **Acceptable.** Identity aliasing managed by RevenueCat backend. |

---

## 6. PostgreSQL Schema and Database Logic Analysis

### 6.1 Database Schema Definition

#### `public.profiles`
Created in [`20261006000000_baseline_schema.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261006000000_baseline_schema.sql#L68-L99) and updated in [`20261102000000_pro_subscription_hardening.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261102000000_pro_subscription_hardening.sql#L4-L7):
```sql
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_pro boolean NOT NULL DEFAULT false;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS pro_expires_at timestamp with time zone;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS rc_last_event_at timestamp with time zone;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS fcm_token text;
```

#### `public.user_entitlements`
Created in [`20261105000000_partner_program_and_entitlements.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261105000000_partner_program_and_entitlements.sql#L127-L140):
```sql
CREATE TABLE IF NOT EXISTS public.user_entitlements (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    product_identifier text NOT NULL DEFAULT 'wizeup_pro',
    source_type text NOT NULL CHECK (source_type IN ('partner_code', 'revenuecat_store', 'admin_grant')),
    source_reference_id text NOT NULL,
    starts_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL,
    status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'expired', 'revoked')),
    revoked_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_user_source_reference UNIQUE (source_type, source_reference_id)
);
```

#### Constraint Flaw in `uq_user_source_reference`
The unique constraint `UNIQUE (source_type, source_reference_id)` is **globally unique across the table rather than scoped per user**.
- When `EntitlementsService.syncRevenueCatEntitlement` executes:
  ```typescript
  INSERT INTO public.user_entitlements (user_id, product_identifier, source_type, source_reference_id, ...)
  VALUES ($1, 'wizeup_pro', 'revenuecat_store', 'store_subscription', ...)
  ON CONFLICT (source_type, source_reference_id) DO UPDATE SET ...
  ```
  The first user to sync claims the row `('revenuecat_store', 'store_subscription')`. When a second user syncs, the conflict triggers and updates the existing row's expiration date, leaving the `user_id` pointing to the first user or corrupting relational ownership.
- *Correct Requirement:* The constraint must be `UNIQUE (user_id, source_type, source_reference_id)` or `source_reference_id` must incorporate the unique customer ID/original transaction ID.

### 6.2 Trigger Protection: `protect_pro_status()`
Source: [`20261102000000_pro_subscription_hardening.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261102000000_pro_subscription_hardening.sql#L9-L21)
```sql
CREATE OR REPLACE FUNCTION public.protect_pro_status()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  IF auth.role() IN ('authenticated', 'anon') THEN
    NEW.is_pro = OLD.is_pro;
    NEW.pro_expires_at = OLD.pro_expires_at;
    NEW.rc_last_event_at = OLD.rc_last_event_at;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE TRIGGER ensure_pro_status_readonly
BEFORE UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.protect_pro_status();
```
- **Security Assessment:** Highly effective at preventing compromised clients or ordinary users from elevating themselves to Pro via `supabase.from('profiles').update({ is_pro: true })`.
- **Admin Side Effect:** Because the Next.js Admin Dashboard uses cookie-based Supabase auth, requests carry `auth.role() = 'authenticated'`. Thus, any direct update to `profiles` performed from `wizeup_admin` is silently stripped.

### 6.3 Automated Expiration Sweep: `sweep_expired_pro_subscriptions()`
Source: [`20261102000000_pro_subscription_hardening.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261102000000_pro_subscription_hardening.sql#L24-L54)
```sql
CREATE OR REPLACE FUNCTION public.sweep_expired_pro_subscriptions()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE public.profiles
  SET is_pro = false
  WHERE is_pro = true
    AND pro_expires_at IS NOT NULL
    AND pro_expires_at < now();
END;
$function$;
```
- Runs every hour at minute 0 (`0 * * * *`) via `pg_cron`.
- **Architectural Gap:** Operates entirely without awareness of `user_entitlements`. If `user_entitlements` contains an active unexpired grant from a different source, `sweep_expired_pro_subscriptions()` revokes the user's Pro status regardless.

---

## 7. Backend Subscription Synchronization Analysis

The core backend service managing subscription synchronization is [`wizeup_backend/src/modules/entitlements/entitlements.service.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/entitlements/entitlements.service.ts).

### 7.1 Authoritative Resolver: `resolveUserProEntitlement`
```typescript
async resolveUserProEntitlement(
  userId: string,
  providedClient?: pg.PoolClient | pg.Pool
): Promise<ResolvedEntitlementStatus> {
  const runner = providedClient || dbPool;

  const res = await runner.query<{
    id: string;
    is_pro: boolean;
    pro_expires_at: Date | null;
  }>(
    `UPDATE public.profiles
     SET is_pro = COALESCE((
       SELECT EXISTS (
         SELECT 1 FROM public.user_entitlements
         WHERE user_id = $1 AND status = 'active' AND expires_at > now()
       )
     ), false),
     pro_expires_at = (
       SELECT MAX(expires_at) FROM public.user_entitlements
       WHERE user_id = $1 AND status = 'active' AND expires_at > now()
     ),
     updated_at = now()
     WHERE id = $1
     RETURNING id, is_pro, pro_expires_at;`,
    [userId]
  );
  ...
}
```
- **Strengths:**
  - Evaluates `is_pro` as the Boolean existence of **any** active, unexpired record in `public.user_entitlements`.
  - Sets `pro_expires_at` to the greatest expiration date (`MAX(expires_at)`) across all active sources.
  - Connects using `dbPool` (direct TCP PostgreSQL connection), so `auth.role()` is `null`, successfully bypassing `protect_pro_status()`.
- **Existing Limitations:**
  - Only called by `grantPartnerCodeEntitlement`, `syncRevenueCatEntitlement`, and `revokeEntitlementBySource`.
  - Never invoked by the Supabase Edge Function webhook.
  - Never invoked by `pg_cron` sweeps.
  - Never invoked by the Admin Dashboard.

### 7.2 Entitlement Stacking: `grantPartnerCodeEntitlement`
In [`entitlements.service.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/entitlements/entitlements.service.ts#L75-L116):
- Queries `MAX(expires_at)` for existing active entitlements.
- If an active grant exists, the new duration is appended to the current expiry date (`baseStart = max_exp`).
- If no active grant exists or the previous grant expired, `baseStart = now()`.
- Inserts the new record into `public.user_entitlements` with `source_type = 'partner_code'`.
- Invokes `resolveUserProEntitlement(userId)` to refresh `public.profiles`.

---

## 8. Flutter Pro State and Feature Dependency Analysis

### 8.1 Composite State Architecture
Source: [`wizeup_mobile/lib/core/providers/subscription_provider.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/providers/subscription_provider.dart#L12-L66)

```mermaid
flowchart TD
    subgraph RevenueCatSDK["RevenueCat Native SDK"]
        PurchasesListener["addCustomerInfoUpdateListener"]
        GetCustInfo["Purchases.getCustomerInfo()"]
    end

    subgraph SupabaseProfile["Supabase User Profile"]
        UserProfileWatcher["ref.watch(userProfileProvider)"]
        ProfileDB[("public.profiles.is_pro")]
    end

    subgraph SubscriptionNotifier["SubscriptionNotifier (Riverpod)"]
        StorePro["_storePro (bool)"]
        ProfilePro["profilePro (bool)"]
        Composite["state = SubscriptionState(isPro: _storePro || profilePro)"]
    end

    subgraph GatedFeatures["UI Feature Controls"]
        Ads["CustomBannerAd (Suppressed if isPro)"]
        PracticeHub["Practice Hub (Years 2000-2020 Unlocked)"]
        Explanations["Question Explanations Unlocked"]
        BlitzReview["Blitz Deep Review Unlocked"]
        ProfileBadge["Pro Plan Badge Displayed"]
    end

    PurchasesListener -->|CustomerInfo| StorePro
    GetCustInfo -->|CustomerInfo| StorePro
    ProfileDB -->|ProfileModel.isPro| UserProfileWatcher
    UserProfileWatcher -->|next.value?.isPro| ProfilePro

    StorePro --> Composite
    ProfilePro --> Composite

    Composite --> Ads
    Composite --> PracticeHub
    Composite --> Explanations
    Composite --> BlitzReview
    Composite --> ProfileBadge
```

### 8.2 Evaluation Analysis & Failure Points
1. **Source Disagreement:**
   - If `_storePro == true` and `profilePro == false`, `isPro` evaluates to `true`.
   - If `_storePro == false` and `profilePro == true`, `isPro` evaluates to `true`.
   - **User Impact:** Access is permissive on the mobile client. However, if a user accesses features that consult the backend API or web portals, `profilePro == false` results in rejection.
2. **Foreground Refresh Omission:**
   `SubscriptionNotifier` does not register a `WidgetsBindingObserver`. When a user backgrounds the app, receives a grant from an administrator, and brings the app back to the foreground, the app does not force a CustomerInfo refresh.
3. **Session Invalidation Gap:**
   While `userProfileProvider` invalidates itself on auth state change ([`user_repository.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/user/data/user_repository.dart#L230-L236)), `SubscriptionNotifier` does not clear `_storePro`. It relies entirely on RevenueCat's listener callback.

### 8.3 Catalog of Pro-Gated Features in Flutter App

| Feature / Screen | Source File | Gating Implementation | Free User Experience | Pro User Experience |
| :--- | :--- | :--- | :--- | :--- |
| **Banner Advertisements** | [`custom_banner_ad.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/widgets/custom_banner_ad.dart#L29) | `if (!ref.read(subscriptionProvider).isPro)` | AdMob Banner displayed at screen base | Completely hidden & unmounted |
| **Historical Exam Years** | [`year_practice_settings_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/practice/presentation/year_practice_settings_screen.dart#L81,L656) | `!ref.read(subscriptionProvider).isPro && year < threshold` | Older exam years show padlock icon; tapping opens paywall | All available past question years accessible |
| **Subject Practice Mode** | [`subject_practice_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/practice/presentation/subject_practice_screen.dart#L86,L160) | `ref.read(subscriptionProvider).isPro` | Daily practice limit enforced | Unlimited questions & full subject selection |
| **Question Explanations** | [`practice_question_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/practice/presentation/practice_question_screen.dart#L72,L663) | `ref.read(subscriptionProvider).isPro` | Step-by-step reasoning obscured or truncated | Full AI-generated / teacher solution breakdown visible |
| **Blitz Mode Analytics** | [`blitz_results_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/practice/presentation/blitz_results_screen.dart#L291) | `ref.watch(subscriptionProvider).isPro` | Raw score displayed only | In-depth topic strengths, pacing analysis, and percentile rank |
| **Practice Hub Dashboard** | [`practice_hub_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/practice/presentation/practice_hub_screen.dart#L58,L494) | `ref.watch(subscriptionProvider).isPro` | Shows "Upgrade to Pro" banner & locked cards | Clean UI with Pro badge and all practice paths enabled |
| **Settings & Profile** | [`settings_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/profile/presentation/settings_screen.dart#L44), [`profile_screen.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/features/profile/presentation/profile_screen.dart#L95) | `ref.watch(subscriptionProvider).isPro \|\| (profile?.isPro ?? false)` | Shows "Free Plan" with Upgrade button | Shows "Pro Plan" with "Manage Subscription" button |

---

## 9. Admin Dashboard Investigation

### 9.1 Architecture & Stack
- **Framework:** Next.js 15 (React 19, TypeScript, Tailwind CSS, Radix UI).
- **Location:** [`/home/ifeanyi/dev/WizeUp/wizeup_admin`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin)
- **Environment & Connectivity:** Configured in [`wizeup_admin/.env.example`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/.env.example):
  - `NEXT_PUBLIC_SUPABASE_URL`
  - `NEXT_PUBLIC_SUPABASE_ANON_KEY`
  - `INTERNAL_BACKEND_URL=http://127.0.0.1:3000` (Points to Fastify API)
  - **No `SUPABASE_SERVICE_ROLE_KEY` is present in the admin frontend.**

### 9.2 Authorization Model
- **Client Auth:** Authenticated via Supabase Auth session cookies (`@supabase/ssr`).
- **Role Verification:** [`wizeup_admin/src/lib/auth.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/lib/auth.ts) queries `public.user_roles` for role `'admin'` or `'super_admin'`.
- **Backend API Proxying:** [`wizeup_admin/src/lib/backend-api.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/lib/backend-api.ts#L13-L41) exports `fetchBackendApi()`. It extracts the Supabase session JWT and forwards it as `Authorization: Bearer ${session.access_token}` to `INTERNAL_BACKEND_URL`.
  - Currently used by `/partners` and `/notifications` actions.
  - **Not used** by `/users` actions.

### 9.3 Existing User Management & Entitlement UI
- **User Detail Screen:** [`wizeup_admin/src/app/(dashboard)/users/[id]/edit/page.tsx`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/app/(dashboard)/users/[id]/edit/page.tsx)
  - Fetches profile, user roles, and `public.user_entitlements` records.
  - Displays existing entitlements list in [`user-form.tsx`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/app/(dashboard)/users/user-form.tsx#L330-L375) (`source_type`, `status`, `starts_at`, `expires_at`).
  - Contains a toggle button for "Pro Subscription" / "Free Account" (L298-327).
- **The Failure in `updateUserProfile`:**
  When an admin toggles "Pro Subscription" and clicks Save, [`actions.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/app/(dashboard)/users/actions.ts#L40-L45) calls:
  ```typescript
  const supabase = await createClient() // Uses anon key + admin user JWT
  const { data, error } = await supabase
    .from('profiles')
    .update(cleanUpdates)
    .eq('id', profileId)
  ```
  Postgres trigger `protect_pro_status()` executes, detects `auth.role() = 'authenticated'`, and resets `NEW.is_pro = OLD.is_pro`. The update produces no database change and no error.

---

## 10. Notifications and Real-Time Synchronization Analysis

### 10.1 FCM Infrastructure
- **Backend Provider:** [`wizeup_backend/src/modules/notifications/providers/push/fcm/fcm.provider.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/notifications/providers/push/fcm/fcm.provider.ts)
  - Implements Google FCM v1 REST API (`https://fcm.googleapis.com/v1/projects/{projectId}/messages:send`).
  - Generates OAuth 2.0 access tokens via Google Service Account private key (`FIREBASE_SERVICE_ACCOUNT`).
- **Device Registration:**
  - Database Table: `public.user_devices` ([`20261022000000_notification_engine.sql`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/supabase/migrations/20261022000000_notification_engine.sql#L34-L49)).
  - Records: `user_id`, `push_token`, `platform`, `is_active`, `last_seen_at`.
  - Supports multiple active devices per user.

### 10.2 Mobile Push Handling Capabilities
- **Source File:** [`wizeup_mobile/lib/core/services/notification_service.dart`](file:///home/ifeanyi/dev/WizeUp/wizeup_mobile/lib/core/services/notification_service.dart)
- **Current Handling:**
  - Foreground: Displays a notification banner via `FlutterLocalNotificationsPlugin` (L97-132).
  - Tap / Click: Routes user to a screen via GoRouter (L211-216).
- **Silent Refresh Capability (Missing):**
  The client does not inspect background data messages for cache invalidation. When an entitlement is granted or revoked, there is currently no handler to execute:
  ```dart
  Purchases.getCustomerInfo();
  ref.read(userProfileProvider.notifier).syncSubscription();
  ```

---

## 11. End-to-End Entitlement Lifecycle Diagrams

### 11.1 Current In-App Store Purchase Flow
```mermaid
sequenceDiagram
    autonumber
    actor User as Student
    participant Flutter as Flutter App
    participant RC as RevenueCat API
    participant Store as Google Play / App Store
    participant Hook as Edge Function (webhook)
    participant DB as PostgreSQL (profiles)

    User->>Flutter: Tap "Subscribe to Pro"
    Flutter->>Store: Purchases.purchasePackage()
    Store-->>Flutter: Transaction Success Receipt
    Flutter->>RC: Sync Receipt
    RC-->>Flutter: Updated CustomerInfo (WizeUp Pro: Active)
    Flutter->>Flutter: _storePro = true (UI Unlocked immediately)
    Flutter->>DB: Trigger syncSubscription() via Backend
    RC->>Hook: Webhook POST (INITIAL_PURCHASE)
    Hook->>DB: UPDATE profiles SET is_pro=true, pro_expires_at=...
    DB-->>Hook: 200 OK
```

### 11.2 Current Admin Grant Failure Flow
```mermaid
sequenceDiagram
    autonumber
    actor Admin as Administrator
    participant Dashboard as Admin Dashboard (Next.js)
    participant ServerAction as Next.js Server Action
    participant Trigger as Postgres protect_pro_status()
    participant DB as PostgreSQL (profiles)
    participant RC as RevenueCat
    participant Flutter as Student Mobile App

    Admin->>Dashboard: Toggle "Pro Subscription" -> Click Save
    Dashboard->>ServerAction: updateUserProfile(profileId, {is_pro: true})
    ServerAction->>DB: supabase.from('profiles').update({is_pro: true}) [auth.role='authenticated']
    DB->>Trigger: BEFORE UPDATE trigger executes
    Trigger->>Trigger: Checks auth.role() in ('authenticated', 'anon') -> TRUE
    Trigger->>DB: NEW.is_pro = OLD.is_pro (Silently reverts to false)
    DB-->>ServerAction: 200 Success (Returned unmodified row)
    ServerAction-->>Dashboard: Success Toast Displayed
    Note over RC,Flutter: RevenueCat & Flutter NEVER notified.<br>Database remains is_pro = false.<br>Student NEVER receives Pro access.
```

### 11.3 Target Unified Administrative Grant Flow (Architectural Model)
```mermaid
sequenceDiagram
    autonumber
    actor Admin as Administrator
    participant Dashboard as Admin Dashboard
    participant Backend as WizeUp Fastify Backend
    participant EntSvc as EntitlementsService
    participant RC as RevenueCat REST API
    participant DB as PostgreSQL
    participant FCM as Firebase Cloud Messaging
    participant Flutter as Student Mobile App

    Admin->>Dashboard: Select duration (e.g. 30 days) & click "Grant Pro"
    Dashboard->>Backend: POST /api/v1/admin/users/:id/entitlements (Admin JWT)
    Backend->>Backend: verifyAdminRole(adminUserId)
    Backend->>EntSvc: grantAdminEntitlement(userId, durationDays, adminId)
    
    par Database and RevenueCat Sync
        EntSvc->>DB: INSERT INTO user_entitlements (source_type='admin_grant', ...)
        EntSvc->>RC: POST /v1/subscribers/{id}/entitlements/WizeUp%20Pro/promotional
    end

    EntSvc->>DB: resolveUserProEntitlement(userId) -> Recalculates MAX(expires_at)
    EntSvc->>DB: UPDATE profiles SET is_pro=true, pro_expires_at=... (via dbPool)
    EntSvc->>DB: Record admin_audit_log entry

    Backend->>FCM: Dispatch targeted silent data message to user_devices
    FCM-->>Flutter: Silent Push ({ type: "ENTITLEMENT_REFRESH" })
    Flutter->>Flutter: Purchases.getCustomerInfo() & ref.refresh(userProfileProvider)
    Flutter->>Flutter: Instant UI update to Pro without app restart
```

---

## 12. Scenario-by-Scenario Failure Analysis

### Scenario A: Administrative Grant
- **Action:** Admin grants 30 days of Pro from the dashboard.
- **Current Behavior:** Server Action runs against `profiles` via cookie client. Trigger `protect_pro_status()` silently reverts `is_pro` to `false`. No `user_entitlements` record created; RevenueCat not notified; mobile app receives nothing.
- **Future Guarantee Required:** Request routes to backend API with admin authorization; creates `admin_grant` in `user_entitlements`; calls RevenueCat promotional API; notifies active devices via FCM data push.

### Scenario B: Administrative Extension
- **Action:** Admin extends an existing promotional entitlement by 30 days.
- **Current Behavior:** Completely unsupported in the admin UI.
- **Future Guarantee Required:** Must stack additively on top of existing `expires_at` in `user_entitlements`, call RevenueCat with the new calculated `end_time_ms`, update `profiles.pro_expires_at`, and log the administrative extension.

### Scenario C: Administrative Revocation
- **Action:** Admin revokes promotional access before expiration.
- **Current Behavior:** Admin UI toggle to "Free Account" fails silently due to `protect_pro_status()`.
- **Future Guarantee Required:** Marks `admin_grant` as `status = 'revoked'` in `user_entitlements`, calls RevenueCat `POST .../revoke_promotionals`, recalculates remaining entitlements via `resolveUserProEntitlement`, and forces client cache invalidation via FCM.

### Scenario D: Paid Subscription Plus Promotional Access
- **Action:** User with an active Google Play subscription receives an administrative grant.
- **Current Behavior:** The system has no concept of stacking across sources. If the store subscription expires, the webhook sets `profiles.is_pro = false`.
- **Future Guarantee Required:** Both records must coexist in `user_entitlements`: `('revenuecat_store', ...)` and `('admin_grant', ...)`. When one expires, `resolveUserProEntitlement` evaluates `EXISTS(...)` across remaining records, ensuring the user stays Pro until the latest `MAX(expires_at)`.

### Scenario E: Promotional Expiry
- **Action:** Promotional entitlement reaches its end timestamp.
- **Current Behavior:** RevenueCat sends `EXPIRATION` webhook. Edge Function sets `profiles.is_pro = false` directly.
- **Future Guarantee Required:** Webhook or backend sweep marks the specific entitlement as `expired` in `user_entitlements`, then calls `resolveUserProEntitlement` to verify no other source remains active before setting `profiles.is_pro = false`.

### Scenario F: Webhook Delivery Failure
- **Action:** RevenueCat processes a grant or renewal, but webhook fails or is delayed.
- **Current Behavior:** Database `profiles.is_pro` remains stale. However, the Flutter client receives Pro directly from RevenueCat SDK (`_storePro = true`).
- **Future Guarantee Required:** When the Flutter app opens or calls `syncSubscription()`, the backend queries RevenueCat REST API, heals the local `user_entitlements` row, and synchronizes `profiles`.

### Scenario G: Duplicate Webhook
- **Action:** RevenueCat sends duplicate webhook deliveries for the same event.
- **Current Behavior:** Webhook checks `rc_last_event_at`. If duplicate or out of order, returns `200 OK` with `{ ignored: 'stale_event' }`.
- **Future Guarantee Required:** Maintain this timestamp idempotency guard, and make `user_entitlements` upserts idempotent using deterministic unique references.

### Scenario H: Offline User
- **Action:** Admin grants Pro while user's mobile device is offline.
- **Current Behavior:** Grant fails on server anyway.
- **Future Guarantee Required:** Server-side grant completes in PostgreSQL and RevenueCat. When device regains connectivity, FCM delivers pending message, or initial app launch fetches fresh CustomerInfo and profile, activating Pro seamlessly.

### Scenario I: Multiple Devices
- **Action:** User is logged in on both a tablet and a phone.
- **Current Behavior:** No synchronized update.
- **Future Guarantee Required:** Backend dispatches FCM data messages to all active tokens registered in `public.user_devices` for that `user_id`.

### Scenario J: Anonymous RevenueCat Identity
- **Action:** User has an anonymous RevenueCat ID (`$RCAnonymousID:...`) differing from their Supabase UUID.
- **Current Behavior:** If admin attempts to grant via Supabase UUID, RevenueCat cannot match the user until `Purchases.logIn(uuid)` is executed.
- **Future Guarantee Required:** Client ensures `Purchases.logIn(session.user.id)` is completed upon auth initialization before paywall or account operations can be mounted.

### Scenario K: Account Switching
- **Action:** User A (Pro) logs out; User B (Free) logs in on the same device.
- **Current Behavior:** `RevenueCatService.logout()` creates a new anonymous ID. If network lags, `_storePro` remains `true` until the update listener fires, briefly granting User B Pro access.
- **Future Guarantee Required:** Explicitly reset `_storePro = false` in `SubscriptionNotifier` upon receiving a user change signal from `authStateProvider`.

### Scenario L: Restore Purchases
- **Action:** User taps "Restore Purchases" after receiving an administrative grant.
- **Current Behavior:** Calls `Purchases.restorePurchases()`, then `syncSubscription()`.
- **Future Guarantee Required:** RevenueCat restore returns the active promotional entitlement; backend preserves both store and administrative records in `user_entitlements` without collision.

### Scenario M: RevenueCat API Failure
- **Action:** Backend cannot reach RevenueCat during an admin grant operation.
- **Current Behavior:** In existing `syncSubscription()`, error is caught and falls back to local database evaluation.
- **Future Guarantee Required:** Admin grant operations must use transactional staging: if RevenueCat API fails, either retry with exponential backoff or abort the transaction and inform the administrator of the external gateway failure.

### Scenario N: Database Synchronization Failure
- **Action:** RevenueCat processes grant successfully, but PostgreSQL database transaction fails.
- **Current Behavior:** Inconsistent state: user is Pro on mobile SDK, but Free in database.
- **Future Guarantee Required:** Execute database transaction first, call RevenueCat API, and if RevenueCat fails, roll back or mark entitlement as `pending_external_sync`.

### Scenario O: Conflicting Entitlement Sources
- **Action:** User has both an active 3-month partner code and a 30-day promotional grant. The 30-day grant expires first.
- **Current Behavior:** The 30-day expiration triggers `profiles.is_pro = false`, destroying access 60 days prematurely.
- **Future Guarantee Required:** Expiration must only expire the specific row in `user_entitlements`. Authoritative status is computed as `MAX(expires_at) FILTER (status = 'active')`, keeping user Pro for the remaining 60 days.

---

## 13. Security and Authorization Assessment

1. **Client Elevation Prevention:**
   The database trigger `protect_pro_status()` on `public.profiles` is secure against untrusted client manipulation. Even if an attacker executes `supabase.from('profiles').update({ is_pro: true })`, the trigger prevents unauthorized elevation.
2. **Admin Dashboard Vulnerability (Current State):**
   The Next.js admin dashboard operates under client session cookies without elevated database credentials. It cannot perform administrative writes on protected profile columns. All administrative mutations **must route through the Fastify backend API**, which authenticates the admin JWT, checks `user_roles`, and executes queries using the privileged `dbPool` connection.
3. **Secret Key Isolation:**
   - `REVENUECAT_SECRET_KEY` is present only in `wizeup_backend` and must **never** be exposed to `wizeup_admin` or `wizeup_mobile`.
   - `RC_WEBHOOK_SECRET` is present only in Supabase Edge Functions.
4. **Service-Role Boundary:**
   Direct PostgreSQL updates must be restricted to the backend `dbPool` or Supabase Edge Functions with verified shared secrets.

---

## 14. Data Consistency and Race-Condition Analysis

1. **Out-of-Order Webhook Delivery:**
   Guarded by `rc_last_event_at`. If network jitter causes an `EXPIRATION` event to arrive after a subsequent `RENEWAL`, the timestamp check drops the stale `EXPIRATION`.
2. **Entitlement Resolver Atomicity:**
   `resolveUserProEntitlement` updates `profiles` using a single atomic SQL statement with subqueries. This prevents read-modify-write race conditions when multiple entitlements are updated concurrently.
3. **Unique Constraint Bug:**
   `uq_user_source_reference UNIQUE (source_type, source_reference_id)` in `user_entitlements` represents an immediate data corruption risk if two users share the same `source_reference_id`. It must be scoped to `(user_id, source_type, source_reference_id)`.

---

## 15. Existing Functionality That Can Be Reused

Rather than reinventing entitlement components, the future implementation can leverage:

1. **`EntitlementsService.resolveUserProEntitlement`** ([`entitlements.service.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/entitlements/entitlements.service.ts#L30-L69)):
   Already implements the exact multi-source mathematical resolution logic (`is_pro = EXISTS(...)`, `pro_expires_at = MAX(...)`).
2. **`AdminPartnersService.verifyAdminRole`** ([`admin-partners.service.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/admin/admin-partners.service.ts#L13-L25)):
   Proven administrative role validation logic querying `public.user_roles`.
3. **`fetchBackendApi` in `wizeup_admin`** ([`wizeup_admin/src/lib/backend-api.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_admin/src/lib/backend-api.ts#L13)):
   Standardized HTTP client that automatically forwards admin session JWTs to the Fastify backend.
4. **`FcmPushProvider`** ([`fcm.provider.ts`](file:///home/ifeanyi/dev/WizeUp/wizeup_backend/src/modules/notifications/providers/push/fcm/fcm.provider.ts)):
   Working FCM v1 push sender capable of dispatching targeted messages to `user_devices`.
5. **Existing `user_entitlements` Table:**
   Already supports `source_type = 'admin_grant'` in its column check constraint.

---

## 16. Missing Functionality and Architectural Gaps

1. **Backend Admin Entitlement Endpoints:**
   No routes exist in `wizeup_backend` for `/api/v1/admin/users/:userId/entitlements` (grant, extend, revoke).
2. **RevenueCat Promotional API Client:**
   The backend can fetch subscribers (`GET /v1/subscribers/...`), but has no service methods to call:
   - `POST /v1/subscribers/.../promotional`
   - `POST /v1/subscribers/.../revoke_promotionals`
3. **Webhook `NON_RENEWING_PURCHASE` Handling:**
   The Supabase Edge Function completely ignores `NON_RENEWING_PURCHASE` events, disconnecting dashboard/API grants from PostgreSQL.
4. **Webhook Multi-Source Awareness:**
   The webhook blindly sets `profiles.is_pro = false` on `EXPIRATION` instead of invoking `resolveUserProEntitlement` or checking if other entitlement sources exist.
5. **`user_entitlements` Constraint Scope:**
   `uq_user_source_reference` omits `user_id`.
6. **Hourly Cron Sweep Isolation:**
   `sweep_expired_pro_subscriptions()` in PostgreSQL ignores `user_entitlements` and checks only `profiles.pro_expires_at`.
7. **Client Foreground & Silent Push Handlers:**
   The Flutter app lacks a `WidgetsBindingObserver` to refresh CustomerInfo upon resuming, and lacks an FCM background data message handler to invalidate subscription state.

---

## 17. Technical Risks and Dependencies

1. **External Gateway Latency & Rate Limits:**
   RevenueCat REST API v1 has a rate limit of 10,000 requests per minute. Synchronous calls from admin dashboard operations must have appropriate timeouts (e.g., 5 seconds) to prevent blocking the admin UI.
2. **RevenueCat Sandbox vs. Production Webhook Configuration:**
   Dashboard promotional grants are fired as **Production** events by RevenueCat. If the project's webhook endpoint in the RevenueCat dashboard is set to "Sandbox Only," grant events will never be dispatched.
3. **Database Constraint Migration Risk:**
   Modifying `uq_user_source_reference` requires a migration. If duplicate data already exists in staging/production, dropping and recreating the constraint with `(user_id, source_type, source_reference_id)` requires pre-migration data cleanup.

---

## 18. Unresolved Questions and External Limitations

1. **RevenueCat Secret Key Configuration:**
   Is `REVENUECAT_SECRET_KEY` currently deployed and valid in the production `wizeup_backend` environment? (It is verified present in the local `.env` definition).
2. **Current Production Webhook Settings:**
   In the live RevenueCat Dashboard, is the Webhook integration configured for "Production", "Sandbox", or "Production and Sandbox"?
3. **App Store Subscription Cancellation Capability:**
   Neither the Admin Dashboard nor RevenueCat REST API can cancel a paid Apple App Store or Google Play recurring subscription on behalf of a user. The admin can only grant/revoke promotional access. Paid store cancellations must be initiated by the subscriber via their store account or RevenueCat Customer Center.

---

## 19. Recommended Architectural Principles for Future Implementation

When the implementation plan is created, it should adhere to these core principles:

1. **Single Source of Truth for Database Writes:**
   All administrative entitlement changes must flow through the Fastify backend API (`wizeup_backend`). The Admin Dashboard must never attempt direct database writes to `profiles` or `user_entitlements`.
2. **Strict Multi-Source Decoupling:**
   `profiles.is_pro` must be treated as a **derived cache**. The authoritative records must live in `public.user_entitlements`. An expiration or revocation from one source (RevenueCat store) must never unconditionally zero out `profiles.is_pro` without evaluating other active sources.
3. **Bi-Directional Synchronization:**
   An administrative grant must be recorded in `user_entitlements` **and** provisioned to RevenueCat via the REST API. This ensures that the user's StoreKit/Google Play receipt layer, Customer Center, and Flutter SDK remain in perfect parity.
4. **Push-Assisted Client Invalidation:**
   Upon any administrative change, the backend should emit a silent FCM push to `user_devices`. The Flutter client handles this message by refreshing `Purchases.getCustomerInfo()` and invalidating `userProfileProvider`, giving the user instant Pro access without requiring a manual app restart.
5. **Idempotent, Transactional Operations:**
   All grant, extend, and revoke operations must be idempotent, backed by database transactions, and fully logged in an administrative audit log.

---
*End of Technical Research Report.*

