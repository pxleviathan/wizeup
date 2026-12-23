# WizeUp Partner Dashboard — Dual Payment System Implementation Plan

## Goal Description

Implement two decoupled payment methods for the WizeUp Lesson Centre Partner Dashboard:
1. **Manual bank transfer with admin payment verification** (Immediate Launch Priority).
2. **Automated Paystack payment integration** (Architecturally prepared, independently configurable, disabled initially).

Both payment methods integrate seamlessly into a shared order management, payment verification, activation-code fulfillment, source-aware entitlement, and notification infrastructure.

---

## Authoritative Architectural Decisions & Resolved Requirements

The following decisions have been approved and form the foundation of this implementation:

### 1. Versioned Payment Submission History & Resubmission Behavior
- **Multi-Attempt Architecture:** Every partner payment submission creates a new, distinct payment-attempt record in `partner_payments` belonging to the original order.
- **Sequential Attempt Numbering:** Each attempt is assigned an incrementing `attempt_number` (`1, 2, 3...`) scoped to the order.
- **Historical Immutability:** Historical rejected submissions, uploaded evidence, and admin rejection reasons are preserved indefinitely and can never be overwritten or deleted.
- **Single Active Submission Guard:** An order may have at most one active submission in `'under_review'` at any time (enforced via partial unique index `idx_partner_payments_single_current`).
- **Resubmission Lifecycle:** When an admin rejects an attempt, the order status transitions to `'rejected'` (order remains open and draft). When the partner resubmits with corrected info, a new payment attempt row is inserted with status `'under_review'`, `attempt_number = prev + 1`, and `is_current = true`, transitioning the order's `payment_status` back to `'under_review'`.
- **Reference Uniqueness Across All Submissions:** Bank transaction references (`provider_transaction_reference`) are strictly unique across all orders and historical submissions. A previously submitted reference cannot be reused.
- **Audit Exposure:** Both partner and admin interfaces expose complete, versioned payment submission history.

### 2. Private Evidence Storage & Access Control
- **Private Bucket:** A dedicated private Supabase Storage bucket named `partner-evidence` (`public = false`).
- **Ownership & Access Verification:** Storage RLS restricts uploads to active authenticated members of approved partner centers for orders owned by their center (`partner-evidence/<center_id>/<order_id>/<attempt_number>-<filename>`).
- **Immutability:** Historical evidence files cannot be modified or replaced once uploaded.
- **Short-Lived Signed URLs:** Admins and center owners access evidence files on-demand using short-lived signed URLs (15-minute expiry). Raw storage URLs are never exposed.

### 3. Central Payment Configuration & Bank Snapshots
- **Central Table (`payment_configurations`):** Contains `id`, `provider`, `is_enabled`, `requires_admin_verification`, `configuration`, `created_at`, `updated_at`.
- **Bank Detail Snapshots:** When payment instructions are generated or a payment submission is recorded, the current bank account details are snapshotted into `partner_payments.bank_account_snapshot` (jsonb). Historical orders retain their original instructions even if global bank details change.
- **Security:** Secret keys (e.g. `PAYSTACK_SECRET_KEY`) are managed strictly via environment variables and never stored in `payment_configurations` or exposed to client-facing APIs.

### 4. Admin & Partner Notifications Subsystem
- **Operations Email Recipient:** Default email recipient for manual payment submission alerts is `partners@wizeup.ng`, centrally configurable via `payment_configurations.configuration->>'adminNotificationEmail'`.
- **In-Dashboard Admin Notifications:** Every manual payment submission also creates an in-dashboard notification record in `public.notifications` for all users holding `admin` or `super_admin` roles.
- **Brevo Email Delivery:** Reuses the existing `BrevoEmailProvider`.
- **Resilience:** Email and notification delivery failures are logged and handled safely; they do not interrupt or roll back database transactions for payment submission, approval, or fulfillment.

---

## 1. Codebase Audit & Reconciled Architecture

```
                    ┌─────────────────────────┐
                    │  wizeup_web (Partner)   │
                    │   Vite + React (SPA)    │
                    └───────────┬─────────────┘
                                │ Bearer Token / REST
                                ▼
┌─────────────────────────────────────────────────────────────┐
│                 wizeup_backend (Fastify)                    │
│                                                             │
│  ┌───────────────────────┐       ┌───────────────────────┐  │
│  │ PartnerOrdersService  │◀─────▶│ PaymentConfigService  │  │
│  └──────────┬────────────┘       └───────────────────────┘  │
│             │                                               │
│             ├───────────────────┬──────────────────────┐    │
│             ▼                   ▼                      ▼    │
│  ┌────────────────────┐ ┌───────────────┐ ┌──────────────┐  │
│  │ActivationCodesServ.│ │PartnerNotif.  │ │AdminPartners │  │
│  └──────────┬─────────┘ └───────┬───────┘ └──────┬───────┘  │
└─────────────┼───────────────────┼────────────────┼──────────┘
              │                   │                │
              ▼                   ▼                ▼
┌─────────────────────────────────────────────────────────────┐
│                 Supabase PostgreSQL 17                      │
│                                                             │
│  • partner_orders (current_payment_id, payment_status)      │
│  • partner_payments (attempt_number, is_current, snapshot)  │
│  • payment_configurations (offline_transfer, paystack)      │
│  • activation_code_batches & activation_codes               │
│  • notifications & notification_outbox                      │
│  • storage.objects (partner-evidence: private bucket)       │
└─────────────────────────────────────────────────────────────┘
                                ▲
                                │ Server Actions
                    ┌───────────┴─────────────┐
                    │  wizeup_admin (Portal)  │
                    │   Next.js 15 (SSR/RSC)  │
                    └─────────────────────────┘
```

### Existing Components Reused Without Duplication
1. **`partner_orders` & `partner_payments` Tables:** Extended with versioning and review columns rather than creating duplicate tables.
2. **`ActivationCodesService` & `code-cipher.ts`:** Reused for AES-256-GCM encryption, SHA-256 hashing, and atomic batch generation.
3. **`EntitlementsService`:** Unaltered; students redeem partner codes into `user_entitlements` with additive stacking.
4. **`BrevoEmailProvider`:** Reused for all transactional emails (`sendOrderCreated`, `sendPaymentSubmitted`, `sendAdminReviewAlert`, `sendPaymentApprovedAndFulfilled`, `sendPaymentRejected`).
5. **`public.notifications`:** Reused to insert in-dashboard alerts for admins.

---

## 2. Unified Order & Versioned Payment Lifecycle

```mermaid
stateDiagram-v2
    [*] --> pending_payment: Partner Creates Order (Draft)
    
    pending_payment --> under_review: Partner Submits Transfer (Attempt #1)
    pending_payment --> paid: Paystack Webhook Verified (Future)
    pending_payment --> cancelled: Cancelled by Partner/Admin
    
    under_review --> paid: Admin Approves Payment Attempt
    under_review --> rejected: Admin Rejects Attempt (Reason Required)
    
    rejected --> under_review: Partner Resubmits Transfer (Attempt #N+1)
    
    paid --> fulfilling: Atomic FOR UPDATE Locking Initiated
    fulfilling --> fulfilled: Batch Generated & Codes Encrypted
    fulfilling --> failed: Generation Error (Recoverable)
    failed --> fulfilling: Admin Retries Fulfillment
    
    fulfilled --> [*]: Codes Ready for Distribution
```

### Independent State Matrix

| Scenario | `partner_orders.order_status` | `partner_orders.payment_status` | Active `partner_payments.status` | Attempt # | Next Permitted Actions |
|---|---|---|---|---|---|
| Order Created | `draft` | `pending_payment` | *No payment row or `pending`* | 0 | Partner selects payment method, views bank info |
| 1st Submission | `draft` | `under_review` | `under_review` | 1 | Admin reviews; Partner tracks review |
| 1st Rejection | `draft` | `rejected` | `rejected` | 1 | Partner views reason and resubmits |
| 2nd Submission | `draft` | `under_review` | `under_review` | 2 | Admin reviews Attempt #2 with full history |
| Approval | `completed` | `paid` | `success` | 2 | Codes generated; Partner downloads CSV |

---

## 3. Database Schema Changes

### Migration: `wizeup_mobile/supabase/migrations/20261118000000_partner_dual_payment_system.sql`

```sql
-- 1. MIGRATE LEGACY ORDER PAYMENT STATUS & EXPAND CONSTRAINT
ALTER TABLE public.partner_orders DROP CONSTRAINT IF EXISTS partner_orders_payment_status_check;

UPDATE public.partner_orders 
SET payment_status = 'pending_payment' 
WHERE payment_status = 'pending';

ALTER TABLE public.partner_orders 
  ADD CONSTRAINT partner_orders_payment_status_check 
  CHECK (payment_status IN ('pending', 'pending_payment', 'under_review', 'paid', 'rejected', 'failed', 'cancelled', 'refunded'));

ALTER TABLE public.partner_orders 
  ALTER COLUMN payment_status SET DEFAULT 'pending_payment';

-- 2. ADD CURRENT PAYMENT POINTER TO ORDERS
ALTER TABLE public.partner_orders
  ADD COLUMN IF NOT EXISTS current_payment_id uuid;

-- 3. EXPAND PARTNER PAYMENTS STATUS & ADD VERSIONED SUBMISSION COLUMNS
ALTER TABLE public.partner_payments DROP CONSTRAINT IF EXISTS partner_payments_status_check;

ALTER TABLE public.partner_payments 
  ADD CONSTRAINT partner_payments_status_check 
  CHECK (status IN ('pending', 'submitted', 'under_review', 'success', 'rejected', 'failed', 'reversed'));

ALTER TABLE public.partner_payments
  ADD COLUMN IF NOT EXISTS attempt_number integer NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS is_current boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS evidence_file_path text,
  ADD COLUMN IF NOT EXISTS transfer_date timestamptz,
  ADD COLUMN IF NOT EXISTS partner_notes text,
  ADD COLUMN IF NOT EXISTS bank_account_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS submitted_by_user_id uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS submitted_at timestamptz,
  ADD COLUMN IF NOT EXISTS rejection_reason text,
  ADD COLUMN IF NOT EXISTS rejected_by_user_id uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS rejected_at timestamptz;

-- Foreign key for current payment reference
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fk_partner_orders_current_payment'
  ) THEN
    ALTER TABLE public.partner_orders
      ADD CONSTRAINT fk_partner_orders_current_payment
      FOREIGN KEY (current_payment_id) REFERENCES public.partner_payments(id) ON DELETE SET NULL;
  END IF;
END $$;

-- Enforce attempt numbering uniqueness per order
ALTER TABLE public.partner_payments DROP CONSTRAINT IF EXISTS uq_partner_payments_order_attempt;
ALTER TABLE public.partner_payments
  ADD CONSTRAINT uq_partner_payments_order_attempt UNIQUE (order_id, attempt_number);

-- Enforce only one active current submission per order
CREATE UNIQUE INDEX IF NOT EXISTS idx_partner_payments_single_current
  ON public.partner_payments(order_id)
  WHERE is_current = true;

CREATE INDEX IF NOT EXISTS idx_partner_payments_order_attempts
  ON public.partner_payments(order_id, attempt_number DESC);

-- 4. CREATE CENTRAL PAYMENT CONFIGURATIONS TABLE
CREATE TABLE IF NOT EXISTS public.payment_configurations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  provider text NOT NULL UNIQUE CHECK (provider IN ('offline_transfer', 'paystack')),
  name text NOT NULL,
  is_enabled boolean NOT NULL DEFAULT false,
  requires_admin_verification boolean NOT NULL DEFAULT true,
  auto_fulfill boolean NOT NULL DEFAULT true,
  configuration jsonb NOT NULL DEFAULT '{}'::jsonb,
  updated_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Seed initial production configuration
INSERT INTO public.payment_configurations (
  provider, name, is_enabled, requires_admin_verification, auto_fulfill, configuration
) VALUES 
  ('offline_transfer', 'Manual Bank Transfer', true, true, true, '{
    "bankName": "First Bank of Nigeria",
    "accountName": "WizeUp Technologies Ltd",
    "accountNumber": "2043928174",
    "sortCode": "011151003",
    "adminNotificationEmail": "partners@wizeup.ng",
    "instructions": "Please transfer the exact amount and quote your Order Reference in your transfer memo. Verification completes within 10-30 minutes during business hours."
  }'::jsonb),
  ('paystack', 'Paystack Online Checkout', false, false, true, '{
    "channels": ["card", "bank", "ussd", "bank_transfer"],
    "currency": "NGN"
  }'::jsonb)
ON CONFLICT (provider) DO NOTHING;

-- 5. PRIVATE EVIDENCE STORAGE BUCKET & RLS POLICIES
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'partner-evidence',
  'partner-evidence',
  false,
  5242880, -- 5 MB
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
ON CONFLICT (id) DO UPDATE SET 
  public = false,
  file_size_limit = 5242880,
  allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf'];

-- Storage RLS: Active partner members can upload evidence for their center
CREATE POLICY "Partners upload order evidence"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'partner-evidence' AND
    EXISTS (
      SELECT 1 FROM public.partner_members pm
      JOIN public.partner_centers pc ON pm.partner_center_id = pc.id
      WHERE pm.user_id = auth.uid()
        AND pm.status = 'active'
        AND pc.status = 'approved'
        AND (storage.foldername(name))[1] = pm.partner_center_id::text
    )
  );

-- Evidence viewing policy: Center owners or admins
CREATE POLICY "Partners view their center evidence"
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'partner-evidence' AND
    (
      public.is_admin() OR
      EXISTS (
        SELECT 1 FROM public.partner_members pm
        WHERE pm.user_id = auth.uid()
          AND pm.status = 'active'
          AND (storage.foldername(name))[1] = pm.partner_center_id::text
      )
    )
  );

-- Admin full access on storage
CREATE POLICY "Admins full access on partner-evidence"
  ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'partner-evidence' AND public.is_admin())
  WITH CHECK (bucket_id = 'partner-evidence' AND public.is_admin());

-- Disallow updates or deletes to maintain evidence immutability
-- (No UPDATE or DELETE policy granted to authenticated users)

-- 6. PAYMENT CONFIGURATION RLS
ALTER TABLE public.payment_configurations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Authenticated users view payment configurations"
  ON public.payment_configurations FOR SELECT TO authenticated
  USING (true);

CREATE POLICY "Admins manage payment configurations"
  ON public.payment_configurations FOR ALL TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());
```

---

## 4. Proposed Implementation Tasks

### Component A: Backend (`wizeup_backend`)

#### [NEW] `src/modules/partner-orders/payment-config.service.ts`
- `getProviderConfig(provider: 'offline_transfer' | 'paystack')`: Returns active configuration.
- `listPublicConfigs()`: Sanitized public configuration (bank details, enablement flag).
- `updateConfig(adminUserId, provider, updates)`: Updates status or instructions and logs audit entry.

#### [NEW] `src/modules/partner-orders/partner-notifications.service.ts`
- Implements resilient Brevo transactional email delivery + in-dashboard admin notifications:
  - `sendOrderCreated(order)`: Sends invoice and payment instructions to partner.
  - `sendPaymentSubmitted(order, payment)`: Acknowledges submission to partner.
  - `sendAdminReviewAlert(order, payment)`:
    - Sends email to `configuration.adminNotificationEmail` (default `partners@wizeup.ng`).
    - Inserts in-dashboard notification into `public.notifications` for all users with `role IN ('admin', 'super_admin')`.
  - `sendPaymentApprovedAndFulfilled(order, batch)`: Sends fulfillment confirmation with batch summary and access link.
  - `sendPaymentRejected(order, payment, reason)`: Sends rejection explanation and resubmission guidance.
- Error safety: All methods wrap delivery in try/catch and log failures, preventing rollback of payment or fulfillment transactions.

#### [MODIFY] `src/modules/partner-orders/payments/offline-transfer.provider.ts`
- Replaces hardcoded bank account strings with dynamic config loaded via `paymentConfigService`.

#### [MODIFY] `src/modules/partner-orders/payments/paystack.provider.ts`
- Checks `paymentConfigService.getProviderConfig('paystack').is_enabled`. Rejects initialization with `BadRequestError` if disabled.

#### [MODIFY] `src/modules/partner-orders/partner-orders.service.ts`
- **`createPaymentSession`**:
  - Validates provider is enabled.
  - Snapshots current bank instructions.
- **`submitManualPayment(userId, orderId, body)`**:
  - Enforces atomic transaction (`withTransaction`).
  - Locks order with `SELECT * FROM partner_orders WHERE id = $1 FOR UPDATE`.
  - Checks order is eligible (`payment_status IN ('pending_payment', 'rejected')`).
  - Calculates `nextAttemptNumber = coalesce(max(attempt_number), 0) + 1`.
  - Marks any existing attempt `is_current = false`.
  - Inserts new attempt with `is_current = true`, `status = 'under_review'`, `attempt_number = nextAttemptNumber`, `evidence_file_path`, `transfer_date`, `partner_notes`, and `bank_account_snapshot`.
  - Updates order: `payment_status = 'under_review'`, `current_payment_id = newPayment.id`.
  - Invokes `partnerNotificationsService.sendPaymentSubmitted` and `sendAdminReviewAlert`.
- **`listOrderPaymentAttempts(userId, orderId)`**:
  - Returns versioned history of attempts for the order.
- **`markPaidAndFulfill`**:
  - Marks current active payment attempt `status = 'success'`.
  - Updates order `payment_status = 'paid'`, `fulfillment_status = 'fulfilled'`.
  - Generates codes and sends `sendPaymentApprovedAndFulfilled`.

#### [MODIFY] `src/modules/admin/admin-partners.service.ts` & `admin-partners.routes.ts`
- **`listPaymentSubmissions(adminUserId, filters)`**:
  - Returns all submissions awaiting review or filtered by status.
- **`getOrderPaymentAttempts(adminUserId, orderId)`**:
  - Returns complete audit history of all attempts for an order.
- **`approveManualPayment(adminUserId, orderId, notes)`**:
  - Validates submission is `under_review`.
  - Invokes `markPaidAndFulfill`.
- **`rejectManualPayment(adminUserId, orderId, reason)`**:
  - Requires mandatory reason (`min(5)`).
  - Updates current attempt: `status = 'rejected'`, `rejection_reason = reason`, `rejected_by_user_id = adminUserId`, `rejected_at = now()`.
  - Updates order `payment_status = 'rejected'`.
  - Dispatches `sendPaymentRejected` email.
- **`getPaymentEvidenceSignedUrl(adminUserId, paymentId)`**:
  - Generates 15-minute signed URL from `partner-evidence` bucket.

#### [MODIFY] `src/modules/partner-orders/payments/payment-webhooks.routes.ts`
- Adds Fastify raw body parser for HMAC-SHA512 verification.
- Validates Paystack is enabled in `payment_configurations`.
- Validates amount and currency match order before fulfilling.

---

### Component B: Partner Portal (`wizeup_web`)

#### [MODIFY] `src/PartnerDashboardView.jsx`
- **Order Placement Modal**:
  - Native `<dialog>` modal with modern focus management.
  - Package selection with price calculation and minimum quantity enforcement.
  - Direct call to `POST /api/v1/partner/orders`.
- **Payment Method & Instructions Component**:
  - Bank Transfer card (active) with copy-to-clipboard for Bank Name, Account Number, Account Name, and Order Reference.
  - Paystack card disabled with "Online Payment (Coming Soon)" badge.
- **Manual Payment Submission & Resubmission Form**:
  - Upload receipt image/PDF directly to `partner-evidence/${centerId}/${orderId}/${attemptNumber}-${filename}`.
  - Client-side validation: Max 5MB, MIME types: `.jpg, .jpeg, .png, .webp, .pdf`.
  - Receipt preview thumbnail.
  - Inputs: Amount Transferred, Bank Reference / Session ID, Transfer Date, Remarks.
- **Versioned Attempts & Order Status Tracker**:
  - Status pills: `Pending Payment`, `Under Review`, `Approved & Fulfilled`, `Payment Rejected`.
  - For rejected orders: prominent banner with the exact admin rejection feedback and "Resubmit Payment Information" action.
  - Expands order details to view attempt history (date, amount, reference, evidence file).

---

### Component C: Admin Dashboard (`wizeup_admin`)

#### [MODIFY] `src/app/(dashboard)/partners/page.tsx` & `partners-client.tsx`
- **Dedicated "Payment Verifications" Review Tab**:
  - Filter by review status (`under_review`, `success`, `rejected`, `all`).
  - Search by Partner Name, Order Reference, and Transaction Reference.
  - Table: Order Ref, Partner Center, Expected Amount, Submitted Amount (highlighted discrepancy badge if unequal), Reference, Transfer Date, Attempt #, Status, Action.
- **Payment Inspection Drawer / Modal**:
  - Side-by-side: Expected vs Submitted Amount.
  - Multi-attempt timeline showing all previous submissions, rejection reasons, and reviewing admins.
  - Embedded image viewer / PDF download via authenticated signed URL.
  - **Approve Payment**: Confirmation dialog with optional reconciliation notes.
  - **Reject Payment**: Modal with mandatory rejection reason textarea.

#### [MODIFY] `src/app/(dashboard)/partners/actions.ts`
- Server actions for `listPaymentSubmissionsAction`, `getOrderAttemptsAction`, `approveManualPaymentAction`, `rejectManualPaymentAction`, and `getEvidenceSignedUrlAction`.

---

## 5. Security & Safeguards Checklist

1. **Server-Side Financial Authority:** Orders compute totals solely server-side (`quantity * unit_price`).
2. **Private Storage:** `partner-evidence` bucket is strictly non-public with RLS and short-lived signed URLs.
3. **Reference Uniqueness:** `UNIQUE (provider_transaction_reference)` prevents reuse of references across any orders or attempts.
4. **Concurrency & Race Condition Protection:** `SELECT ... FOR UPDATE` row locks guarantee that simultaneous approvals or webhook events execute idempotently.
5. **HMAC Webhook Validation:** Paystack webhooks verify raw payload stream with HMAC-SHA512.
6. **Immutable Historical Records:** Old payment attempts are never deleted or modified upon resubmission.

---

## 6. Verification & Testing Strategy

### Automated Tests (`wizeup_backend`)
```bash
npm --prefix wizeup_backend run test
```
- **New Unit & Integration Tests:**
  - `payment-config.service.test.ts`: Verify public configuration retrieval and admin updates.
  - `partner-orders.service.test.ts`:
    - Order creation with wholesale pricing.
    - Payment submission creating Attempt #1.
    - Admin rejection storing reason and transitioning order to `rejected`.
    - Resubmission creating Attempt #2 with `is_current = true` and `attempt_number = 2`.
    - Attempt to reuse duplicate transaction reference (expect 400 Conflict).
    - Concurrent approval test with `FOR UPDATE` idempotency.
  - `payment-webhooks.test.ts`: Raw body HMAC signature verification and rejection when Paystack disabled.

### Frontend Builds & Linting
```bash
npm --prefix wizeup_web run build
npm --prefix wizeup_admin run lint
npm --prefix wizeup_admin run build
```

### Manual E2E Test Matrix
1. **End-to-End Approval Path:** Approved partner creates order -> Views bank instructions -> Submits payment with receipt -> Admin reviews in payment queue -> Admin approves -> Codes generated -> Partner exports CSV.
2. **Rejection & Resubmission Path:** Admin rejects Attempt #1 with "Invalid transaction reference" -> Partner sees feedback in dashboard -> Partner resubmits with new reference as Attempt #2 -> Admin reviews and approves -> Codes generated.
3. **Guardrails:** Unapproved partner cannot create order; disabled Paystack returns clean error; unauthenticated users cannot access private receipts.

---

## Modern Web Guidance Compliance
- **`dialog`**: Native `<dialog>` elements for modal workflows with `showModal()`, `dialog:modal { overscroll-behavior: contain; }`, `::backdrop`, and accessible heading labeling (`aria-labelledby`).
- **`forms`**: Semantic `<form>` wrapping, explicit `type="button"` on non-submit triggers, client-side MIME type filtering, file size restrictions, accessible error descriptions with `aria-describedby` and `role="alert"`.
