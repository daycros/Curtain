# Curtain

Event and performance escrow for venues and performers on the Stacks blockchain. Curtain manages the full lifecycle of a live performance engagement — from booking creation and deposit collection, through rider compliance verification, to post-show payout or dispute resolution.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Booking Lifecycle](#booking-lifecycle)
- [Contract Reference](#contract-reference)
  - [Read-Only Functions](#read-only-functions)
  - [Public Functions](#public-functions)
- [Error Codes](#error-codes)
- [Constants](#constants)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)

---

## Overview

Curtain replaces informal, trust-based booking agreements with an on-chain escrow contract. A venue creates a booking, the performer pays a deposit to confirm the engagement, rider requirements are tracked and verified, and the escrow is released to the performer upon successful completion. If either party defaults, funds are protected through cancellation logic, no-show recovery, and a platform-mediated dispute resolution system.

The platform charges a 2.5% fee on successful performer payouts, including dispute awards made in the performer's favor.

---

## Features

- **Structured booking creation** — venues define the total fee, deposit amount, and block-height deadlines for activation and completion
- **Performer deposit escrow** — STX funds are locked in the contract at confirmation and held until resolution
- **Rider management** — up to 20 rider line items per booking, categorized and added by either party before activation
- **Compliance gating** — the show cannot be activated until the venue marks every rider item as fulfilled
- **Deadline enforcement** — activate and complete deadlines are enforced at the contract level, not by convention
- **No-show refund** — if the activate deadline passes without activation, the venue can reclaim the deposited funds
- **Dispute resolution** — either party can freeze escrow and submit a note; the platform owner adjudicates and directs funds
- **Platform fee collection** — 2.5% fee on all successful payouts, withdrawable by the contract owner to any recipient
- **Deadline rescheduling** — venues can update deadlines while the booking is still in a pre-active state

---

## Booking Lifecycle

```
[PENDING] --> pay-deposit --> [CONFIRMED] --> activate-event --> [ACTIVE] --> complete-event --> [COMPLETED] --> release-payout --> [PAID]
    |               |                |                                                                |
    |          cancel-booking    cancel-booking                                                  open-dispute
    |               |                |                                                                |
    +---------------+----------------+---------> [CANCELLED]                                   [DISPUTED] --> resolve-dispute --> [PAID | CANCELLED]
                                     |
                             claim-no-show-refund --> [CANCELLED]
```

| Status | Code | Description |
|---|---|---|
| PENDING | 0 | Booking created, awaiting performer deposit |
| CONFIRMED | 1 | Deposit paid, riders may be added |
| ACTIVE | 2 | Event activated, show in progress |
| COMPLETED | 3 | Show finished, payout window open |
| PAID | 4 | Performer paid out |
| CANCELLED | 5 | Cancelled before show or via no-show/dispute |
| DISPUTED | 6 | Under platform dispute resolution |

---

## Contract Reference

### Read-Only Functions

---

#### `get-booking`

Returns the full booking record for the given ID, or `none` if it does not exist.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking identifier |

**Returns:** `(optional { venue, performer, total-fee, deposit-amount, escrow-balance, status, activate-deadline, complete-deadline, rider-count, riders-complied, created-at, completed-at, dispute-initiator })`

---

#### `get-rider`

Returns the rider line item for the given booking and rider ID, or `none` if it does not exist.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking identifier |
| `rider-id` | `uint` | The rider identifier |

**Returns:** `(optional { description, category, complied, added-by, added-at })`

---

#### `get-dispute-note`

Returns the most recently submitted dispute note for a booking, or `none` if no dispute has been filed.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking identifier |

**Returns:** `(optional { note, submitted-by, submitted-at })`

---

#### `get-platform-fees`

Returns the total accumulated platform fees not yet withdrawn.

**Parameters:** None

**Returns:** `uint`

---

#### `get-next-booking-id`

Returns the ID that will be assigned to the next booking created.

**Parameters:** None

**Returns:** `uint`

---

#### `compute-platform-fee`

Returns the platform fee (2.5%) for a given micro-STX amount. Useful for computing expected deductions off-chain before calling `release-payout`.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount in micro-STX |

**Returns:** `uint`

---

#### `compute-performer-payout`

Returns the net amount a performer would receive after the platform fee is deducted from the provided escrow balance.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `escrow-balance` | `uint` | Escrow balance in micro-STX |

**Returns:** `uint`

---

#### `all-riders-complied`

Returns `true` if every rider item on the booking has been marked as complied, or if the booking has no riders. Returns `false` otherwise.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking identifier |

**Returns:** `bool`

---

### Public Functions

---

#### `create-booking`

Called by a venue to propose a new engagement. Stores the booking in `PENDING` status. No funds are transferred at this stage.

**Caller:** Venue

**Parameters**

| Name | Type | Description |
|---|---|---|
| `performer` | `principal` | The performer's Stacks address |
| `total-fee` | `uint` | Total agreed performance fee in micro-STX |
| `deposit-amount` | `uint` | Portion of the fee to hold in escrow (must be > 0 and <= total-fee) |
| `activate-deadline` | `uint` | Block height by which the event must be activated |
| `complete-deadline` | `uint` | Block height by which the event must be marked complete (must be > activate-deadline) |

**Returns:** `(ok uint)` — the new booking ID

**Validations:**
- `tx-sender` cannot be the same principal as `performer`
- `total-fee` must be greater than zero
- `deposit-amount` must be greater than zero and at most `total-fee`
- `activate-deadline` must be at least `MIN-ADVANCE-BLOCKS` (6) beyond the current block height
- `complete-deadline` must be strictly greater than `activate-deadline`

---

#### `pay-deposit`

Called by the performer to transfer the deposit into escrow and move the booking to `CONFIRMED` status.

**Caller:** Performer

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to confirm |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the performer on the booking
- Booking must be in `PENDING` status
- Current block height must be before `activate-deadline`
- STX transfer of `deposit-amount` from caller to contract must succeed

---

#### `add-rider-item`

Adds a rider requirement to the booking. Either the venue or the performer may add riders. Riders can only be added while the booking is `PENDING` or `CONFIRMED`. A maximum of 20 riders is enforced per booking.

**Caller:** Venue or Performer

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to attach the rider to |
| `description` | `(string-ascii 256)` | Human-readable description of the requirement |
| `category` | `(string-ascii 64)` | Category label (e.g. `technical`, `hospitality`, `security`) |

**Returns:** `(ok uint)` — the new rider ID

**Validations:**
- Caller must be the venue or performer on the booking
- Booking must be in `PENDING` or `CONFIRMED` status
- Rider count must be below 20

---

#### `mark-rider-complied`

Venue calls this to acknowledge that a specific rider requirement has been met. A rider can only be marked complied once. All riders must be marked complied before `activate-event` can be called.

**Caller:** Venue

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking the rider belongs to |
| `rider-id` | `uint` | The rider to mark as complied |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the venue on the booking
- Booking must be in `CONFIRMED` or `ACTIVE` status
- Rider must not already be marked as complied

---

#### `activate-event`

Venue calls this when the show day arrives to move the booking to `ACTIVE` status. All rider requirements must be marked complied before activation is permitted (if any riders exist).

**Caller:** Venue

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to activate |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the venue on the booking
- Booking must be in `CONFIRMED` status
- Current block height must be at or before `activate-deadline`
- All rider items (if any) must be marked complied

---

#### `complete-event`

Venue calls this after the performance ends to signal success. Moves the booking to `COMPLETED` and opens the payout window for the performer.

**Caller:** Venue

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to complete |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the venue on the booking
- Booking must be in `ACTIVE` status
- Current block height must be at or before `complete-deadline`

---

#### `release-payout`

Performer calls this after completion to collect their earnings. A 2.5% platform fee is deducted from the escrow balance before the net amount is transferred to the performer. The fee is accumulated in `platform-fees-collected`.

**Caller:** Performer

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The completed booking |

**Returns:** `(ok uint)` — the net payout amount sent to the performer

**Validations:**
- Caller must be the performer on the booking
- Booking must be in `COMPLETED` status
- Net payout after fee deduction must be greater than zero

---

#### `cancel-booking`

Cancels a booking. In `PENDING` status, either party may cancel with no financial consequence. In `CONFIRMED` status, only the venue may cancel, and the full deposit is refunded to the performer.

**Caller:** Venue or Performer (Pending); Venue only (Confirmed)

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to cancel |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the venue or performer on the booking
- Booking must be in `PENDING` or `CONFIRMED` status
- If `CONFIRMED`, the escrow refund transfer to the performer must succeed

---

#### `claim-no-show-refund`

If the performer never triggered activation and the `activate-deadline` has passed, the venue may reclaim the deposit. The performer forfeits the deposit in this scenario.

**Caller:** Venue

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to recover funds from |

**Returns:** `(ok uint)` — the escrow amount returned to the venue

**Validations:**
- Caller must be the venue on the booking
- Booking must be in `CONFIRMED` status
- Current block height must be strictly greater than `activate-deadline`

---

#### `open-dispute`

Either party may open a dispute on a booking in `CONFIRMED`, `ACTIVE`, or `COMPLETED` status. The booking is frozen at `DISPUTED` and escrow cannot move until the platform resolves it. A freeform note is stored on-chain.

**Caller:** Venue or Performer

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to dispute |
| `note` | `(string-ascii 512)` | Description of the dispute |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the venue or performer on the booking
- Booking must be in `CONFIRMED`, `ACTIVE`, or `COMPLETED` status

---

#### `resolve-dispute`

Platform owner resolves a disputed booking. If `award-venue` is `true`, the full escrow is returned to the venue and the booking is cancelled. If `false`, the performer receives the escrow net of the platform fee, and the booking is marked `PAID`.

**Caller:** Contract owner only

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The disputed booking to resolve |
| `award-venue` | `bool` | If `true`, award funds to venue; if `false`, award net funds to performer |

**Returns:** `(ok uint)` — the amount transferred

**Validations:**
- Caller must be `CONTRACT-OWNER`
- Booking must be in `DISPUTED` status
- Escrow balance must be greater than zero

---

#### `withdraw-platform-fees`

Contract owner withdraws all accumulated platform fees to a specified recipient address.

**Caller:** Contract owner only

**Parameters**

| Name | Type | Description |
|---|---|---|
| `recipient` | `principal` | Address to receive the platform fees |

**Returns:** `(ok uint)` — the amount withdrawn

**Validations:**
- Caller must be `CONTRACT-OWNER`
- Accumulated fees must be greater than zero

---

#### `update-booking-deadlines`

Venue may reschedule the activation and completion deadlines before the show goes live. Both new deadlines must be in the future and logically ordered.

**Caller:** Venue

**Parameters**

| Name | Type | Description |
|---|---|---|
| `booking-id` | `uint` | The booking to update |
| `new-activate-dl` | `uint` | New activation deadline as a block height |
| `new-complete-dl` | `uint` | New completion deadline as a block height |

**Returns:** `(ok true)`

**Validations:**
- Caller must be the venue on the booking
- Booking must be in `PENDING` or `CONFIRMED` status
- `new-activate-dl` must be at least `MIN-ADVANCE-BLOCKS` (6) beyond the current block height
- `new-complete-dl` must be strictly greater than `new-activate-dl`

---

## Error Codes

| Constant | Code | Description |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | u100 | Caller does not have permission for this action |
| `ERR-BOOKING-NOT-FOUND` | u101 | No booking exists with the given ID |
| `ERR-BOOKING-EXISTS` | u102 | A booking already exists at this ID (reserved) |
| `ERR-INVALID-STATUS` | u103 | The booking is not in the required status |
| `ERR-INVALID-AMOUNT` | u104 | A zero or out-of-range amount was provided |
| `ERR-TRANSFER-FAILED` | u105 | STX transfer failed |
| `ERR-INVALID-WINDOW` | u106 | A deadline is in the past or logically inconsistent |
| `ERR-RIDER-NOT-FOUND` | u107 | No rider exists with the given ID on this booking |
| `ERR-RIDER-ALREADY-EXISTS` | u108 | Rider already exists (reserved) |
| `ERR-RIDER-ALREADY-SET` | u109 | The rider has already been marked complied |
| `ERR-NOT-VENUE` | u110 | Caller is not the venue on this booking |
| `ERR-NOT-PERFORMER` | u111 | Caller is not the performer on this booking |
| `ERR-DEADLINE-PASSED` | u112 | The required deadline has already passed |
| `ERR-DEADLINE-NOT-PASSED` | u113 | The deadline has not yet passed (e.g. for no-show claims) |
| `ERR-NO-FEES-TO-WITHDRAW` | u114 | No platform fees have been accumulated |
| `ERR-INVALID-PRINCIPAL` | u115 | An invalid or self-referential principal was provided |
| `ERR-MAX-RIDERS-REACHED` | u116 | The booking already has the maximum of 20 rider items |

---

## Constants

| Name | Value | Description |
|---|---|---|
| `PLATFORM-FEE-BPS` | 250 | Platform fee in basis points (2.5%) |
| `BPS-DENOMINATOR` | 10000 | Basis point denominator |
| `MAX-RIDERS` | 20 | Maximum rider line items per booking |
| `MIN-ADVANCE-BLOCKS` | 6 | Minimum blocks ahead for any activation deadline (~1 hour at 10 min/block) |
| `NO-SHOW-GRACE-BLOCKS` | 288 | Referenced grace period after activate-deadline (~48 hours) |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org/) v18 or later (optional, for test tooling)
- [Stacks CLI](https://github.com/hirosystems/stacks.js) (optional, for manual deployment)

### Clone and initialize

```bash
git clone https://your-repo/curtain.git
cd curtain
clarinet integrate
```

### Project structure

```
curtain/
  contracts/
    curtain.clar        # Main contract
  tests/
    curtain.test.ts     # Clarinet unit tests
  Clarinet.toml         # Project configuration
  settings/
    Devnet.toml
    Testnet.toml
    Mainnet.toml
```

### Add the contract to Clarinet.toml

If you are adding Curtain to an existing Clarinet project, add the following entry under `[contracts]` in your `Clarinet.toml`:

```toml
[contracts.curtain]
path = "contracts/curtain.clar"
clarity_version = 3
epoch = "3.0"
```

---

## Running Tests

```bash
# Run all tests
clarinet test

# Run with coverage
clarinet test --coverage

# Run a specific test file
clarinet test tests/curtain.test.ts
```

To open the interactive Clarinet console and call functions manually:

```bash
clarinet console
```

Example console session:

```clarity
;; Create a booking (venue = deployer, performer = wallet_1)
(contract-call? .curtain create-booking
  'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5
  u1000000000
  u250000000
  u100
  u200)

;; Check the booking
(contract-call? .curtain get-booking u1)
```

---

## Deployment

### Testnet

1. Configure your deployer account in `settings/Testnet.toml` with a funded Stacks testnet address.

2. Deploy using the Clarinet CLI:

```bash
clarinet deployments apply --testnet
```

3. Alternatively, use the Stacks CLI directly:

```bash
stx deploy_contract \
  contracts/curtain.clar \
  curtain \
  0 \
  <nonce> \
  <private-key> \
  --testnet
```

4. Verify deployment on the [Stacks Testnet Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Fund your deployer address with sufficient STX to cover the deployment fee (contract size determines cost).

2. Review all `define-constant` values — particularly `PLATFORM-FEE-BPS` — before deploying.

3. Deploy using the Clarinet deployment plan:

```bash
clarinet deployments apply --mainnet
```

4. Confirm the deployment transaction on the [Stacks Explorer](https://explorer.hiro.so/).

5. Record the deployed contract address. It will follow the format:

```
<deployer-address>.curtain
```

### Post-deployment checklist

- Verify `CONTRACT-OWNER` is set to the intended deployer address (it is bound at deploy time via `tx-sender`)
- Test `create-booking` with a small value on testnet before going live
- Confirm `withdraw-platform-fees` is callable from the owner address
- Set up monitoring for `STATUS-DISPUTED` bookings so the platform can respond promptly

---

## Security Considerations

- **CONTRACT-OWNER is immutable.** The owner is bound at deployment time using `tx-sender` and cannot be changed. Deploy from the address that will permanently own the contract.
- **Platform fee is hard-coded.** The 2.5% fee rate is a compile-time constant and cannot be changed without redeploying the contract.
- **No partial deposit support.** The deposit must be paid in full by the performer in a single transaction. Partial payments are not accepted.
- **Dispute resolution is centralized.** The `resolve-dispute` function grants the contract owner full discretion over escrowed funds in disputed bookings. Parties should review the platform's off-chain dispute policy before engaging.
- **No performer cancellation after confirmation.** Once a deposit is paid, only the venue can cancel and trigger a refund. Performers cannot unilaterally withdraw from a confirmed engagement.
- **Rider compliance is self-reported by the venue.** The contract enforces that the venue marks riders complied before activation but cannot verify real-world fulfillment. Disputes are the recourse for non-compliance.
- **Block height deadlines are approximate.** Stacks block times are not perfectly regular. Deadlines expressed in block heights should account for variance when computing expected calendar times.