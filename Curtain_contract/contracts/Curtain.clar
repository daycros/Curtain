;; Curtain - Event and Performance Escrow Contract
;; Handles booking deposits, rider compliance, and post-show payout logic
;; for venues and performers on the Stacks blockchain.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-BOOKING-NOT-FOUND     (err u101))
(define-constant ERR-BOOKING-EXISTS        (err u102))
(define-constant ERR-INVALID-STATUS        (err u103))
(define-constant ERR-INVALID-AMOUNT        (err u104))
(define-constant ERR-TRANSFER-FAILED       (err u105))
(define-constant ERR-INVALID-WINDOW        (err u106))
(define-constant ERR-RIDER-NOT-FOUND       (err u107))
(define-constant ERR-RIDER-ALREADY-EXISTS  (err u108))
(define-constant ERR-RIDER-ALREADY-SET     (err u109))
(define-constant ERR-NOT-VENUE             (err u110))
(define-constant ERR-NOT-PERFORMER         (err u111))
(define-constant ERR-DEADLINE-PASSED       (err u112))
(define-constant ERR-DEADLINE-NOT-PASSED   (err u113))
(define-constant ERR-NO-FEES-TO-WITHDRAW   (err u114))
(define-constant ERR-INVALID-PRINCIPAL     (err u115))
(define-constant ERR-MAX-RIDERS-REACHED    (err u116))

;; Booking status codes
(define-constant STATUS-PENDING    u0)  ;; Created, awaiting deposit
(define-constant STATUS-CONFIRMED  u1)  ;; Deposit paid by performer
(define-constant STATUS-ACTIVE     u2)  ;; Event is live / in-progress
(define-constant STATUS-COMPLETED  u3)  ;; Show done, payout ready
(define-constant STATUS-PAID       u4)  ;; Performer paid out
(define-constant STATUS-CANCELLED  u5)  ;; Cancelled before show
(define-constant STATUS-DISPUTED   u6)  ;; Under dispute resolution

;; Platform fee: 250 basis points = 2.5%
(define-constant PLATFORM-FEE-BPS u250)
(define-constant BPS-DENOMINATOR  u10000)

;; Maximum rider line items per booking
(define-constant MAX-RIDERS u20)

;; Minimum blocks before a booking can be activated (roughly 1 hour at ~10 min/block)
(define-constant MIN-ADVANCE-BLOCKS u6)

;; Blocks after activate-deadline before venue can claim no-show refund (roughly 48 hours)
(define-constant NO-SHOW-GRACE-BLOCKS u288)

;; ============================================================
;; DATA VARIABLES
;; ============================================================

(define-data-var next-booking-id uint u1)
(define-data-var next-rider-id   uint u1)
(define-data-var platform-fees-collected uint u0)

;; ============================================================
;; MAPS
;; ============================================================

;; Core booking record
(define-map bookings
  { booking-id: uint }
  {
    venue:              principal,  ;; Venue that created the booking
    performer:          principal,  ;; Performer who will play the show
    total-fee:          uint,       ;; Total agreed fee in micro-STX
    deposit-amount:     uint,       ;; Deposit held in escrow (subset of total-fee)
    escrow-balance:     uint,       ;; Current funds held in this contract for booking
    status:             uint,       ;; STATUS-* constant
    activate-deadline:  uint,       ;; Block height by which show must be activated
    complete-deadline:  uint,       ;; Block height by which completion must be called
    rider-count:        uint,       ;; Number of rider items attached
    riders-complied:    bool,       ;; True once venue marks all riders met
    created-at:         uint,       ;; Block height of creation
    completed-at:       uint,       ;; Block height when completed (0 if not yet)
    dispute-initiator:  (optional principal)
  }
)

;; Rider line items per booking
(define-map riders
  { booking-id: uint, rider-id: uint }
  {
    description: (string-ascii 256),
    category:    (string-ascii 64),   ;; e.g. "technical", "hospitality", "security"
    complied:    bool,
    added-by:    principal,
    added-at:    uint
  }
)

;; Tracks each booking's rider IDs for iteration
(define-map booking-rider-ids
  { booking-id: uint, index: uint }
  { rider-id: uint }
)

;; Dispute notes (one per booking, last write wins)
(define-map dispute-notes
  { booking-id: uint }
  { note: (string-ascii 512), submitted-by: principal, submitted-at: uint }
)

;; ============================================================
;; READ-ONLY HELPERS
;; ============================================================

(define-read-only (get-booking (booking-id uint))
  (map-get? bookings { booking-id: booking-id })
)

(define-read-only (get-rider (booking-id uint) (rider-id uint))
  (map-get? riders { booking-id: booking-id, rider-id: rider-id })
)

(define-read-only (get-dispute-note (booking-id uint))
  (map-get? dispute-notes { booking-id: booking-id })
)

(define-read-only (get-platform-fees)
  (var-get platform-fees-collected)
)

(define-read-only (get-next-booking-id)
  (var-get next-booking-id)
)

;; Compute the platform fee for a given amount
(define-read-only (compute-platform-fee (amount uint))
  (/ (* amount PLATFORM-FEE-BPS) BPS-DENOMINATOR)
)

;; Compute performer payout net of platform fee
(define-read-only (compute-performer-payout (escrow-balance uint))
  (let ((fee (compute-platform-fee escrow-balance)))
    (- escrow-balance fee)
  )
)

;; Internal fold helper: checks compliance for one index, short-circuits on failure
(define-private (check-rider-at-index
    (index uint)
    (acc   { booking-id: uint, total: uint, all-complied: bool }))
  ;; Skip indices beyond the rider count, or if we already found a non-complied rider
  (if (or (not (get all-complied acc)) (>= index (get total acc)))
    acc
    (match (map-get? booking-rider-ids { booking-id: (get booking-id acc), index: index })
      entry
        (match (map-get? riders { booking-id: (get booking-id acc), rider-id: (get rider-id entry) })
          rider-item
            (if (get complied rider-item)
              acc
              (merge acc { all-complied: false })
            )
          (merge acc { all-complied: false })
        )
      (merge acc { all-complied: false })
    )
  )
)

;; Check whether all riders for a booking are complied
;; Uses fold over a fixed list of MAX-RIDERS (u20) indices - no recursion needed.
(define-read-only (all-riders-complied (booking-id uint))
  (match (map-get? bookings { booking-id: booking-id })
    booking
      (let (
        (result (fold check-rider-at-index
                      (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9
                            u10 u11 u12 u13 u14 u15 u16 u17 u18 u19)
                      { booking-id: booking-id,
                        total:      (get rider-count booking),
                        all-complied: true }))
      )
        (get all-complied result)
      )
    false
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS
;; ============================================================

;; ------------------------------------------------------------------
;; create-booking
;; Called by a venue to propose an engagement.
;; - total-fee:         Agreed performance fee in micro-STX
;; - deposit-amount:    Portion held in escrow (must be <= total-fee)
;; - activate-deadline: Block height by which the show must be activated
;; - complete-deadline: Block height by which completion must be called
;;                      (must be > activate-deadline)
;; ------------------------------------------------------------------
(define-public (create-booking
    (performer         principal)
    (total-fee         uint)
    (deposit-amount    uint)
    (activate-deadline uint)
    (complete-deadline uint))

  (let (
    (booking-id    (var-get next-booking-id))
    (current-block stacks-block-height)
  )
    ;; Validations
    (asserts! (not (is-eq tx-sender performer))  ERR-INVALID-PRINCIPAL)
    (asserts! (> total-fee u0)                   ERR-INVALID-AMOUNT)
    (asserts! (<= deposit-amount total-fee)       ERR-INVALID-AMOUNT)
    (asserts! (> deposit-amount u0)              ERR-INVALID-AMOUNT)
    (asserts! (> activate-deadline
                 (+ current-block MIN-ADVANCE-BLOCKS))
              ERR-INVALID-WINDOW)
    (asserts! (> complete-deadline activate-deadline) ERR-INVALID-WINDOW)

    ;; Store booking
    (map-set bookings
      { booking-id: booking-id }
      {
        venue:             tx-sender,
        performer:         performer,
        total-fee:         total-fee,
        deposit-amount:    deposit-amount,
        escrow-balance:    u0,
        status:            STATUS-PENDING,
        activate-deadline: activate-deadline,
        complete-deadline: complete-deadline,
        rider-count:       u0,
        riders-complied:   false,
        created-at:        current-block,
        completed-at:      u0,
        dispute-initiator: none
      }
    )

    (var-set next-booking-id (+ booking-id u1))
    (ok booking-id)
  )
)

;; ------------------------------------------------------------------
;; pay-deposit
;; Performer calls this to lock funds into escrow and confirm the gig.
;; Transfers exactly deposit-amount from performer to this contract.
;; ------------------------------------------------------------------
(define-public (pay-deposit (booking-id uint))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get performer booking)) ERR-NOT-PERFORMER)
    (asserts! (is-eq (get status booking) STATUS-PENDING) ERR-INVALID-STATUS)
    (asserts! (< stacks-block-height (get activate-deadline booking))
              ERR-DEADLINE-PASSED)

    ;; Transfer deposit from performer to contract
    (try! (stx-transfer? (get deposit-amount booking) tx-sender (as-contract tx-sender)))

    ;; Update booking
    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        escrow-balance: (get deposit-amount booking),
        status:         STATUS-CONFIRMED
      })
    )
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; add-rider-item
;; Either the venue or performer can add rider requirements before the
;; show is activated. Riders describe technical, hospitality, or
;; security requirements that the venue must fulfill.
;; ------------------------------------------------------------------
(define-public (add-rider-item
    (booking-id  uint)
    (description (string-ascii 256))
    (category    (string-ascii 64)))

  (let (
    (booking   (unwrap! (map-get? bookings { booking-id: booking-id })
                        ERR-BOOKING-NOT-FOUND))
    (rider-id  (var-get next-rider-id))
    (rider-idx (get rider-count booking))
  )
    ;; Only venue or performer may add riders
    (asserts! (or (is-eq tx-sender (get venue booking))
                  (is-eq tx-sender (get performer booking)))
              ERR-NOT-AUTHORIZED)
    ;; Only while pending or confirmed
    (asserts! (or (is-eq (get status booking) STATUS-PENDING)
                  (is-eq (get status booking) STATUS-CONFIRMED))
              ERR-INVALID-STATUS)
    ;; Cap at MAX-RIDERS
    (asserts! (< rider-idx MAX-RIDERS) ERR-MAX-RIDERS-REACHED)

    (map-set riders
      { booking-id: booking-id, rider-id: rider-id }
      {
        description: description,
        category:    category,
        complied:    false,
        added-by:    tx-sender,
        added-at:    stacks-block-height
      }
    )

    ;; Track the rider id at this index for the booking
    (map-set booking-rider-ids
      { booking-id: booking-id, index: rider-idx }
      { rider-id: rider-id }
    )

    ;; Increment counters
    (map-set bookings
      { booking-id: booking-id }
      (merge booking { rider-count: (+ rider-idx u1) })
    )
    (var-set next-rider-id (+ rider-id u1))
    (ok rider-id)
  )
)

;; ------------------------------------------------------------------
;; mark-rider-complied
;; Venue calls this to acknowledge that a specific rider requirement
;; has been fulfilled. Once all riders are marked, the booking can be
;; activated.
;; ------------------------------------------------------------------
(define-public (mark-rider-complied (booking-id uint) (rider-id uint))
  (let (
    (booking    (unwrap! (map-get? bookings { booking-id: booking-id })
                         ERR-BOOKING-NOT-FOUND))
    (rider-item (unwrap! (map-get? riders { booking-id: booking-id, rider-id: rider-id })
                         ERR-RIDER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get venue booking)) ERR-NOT-VENUE)
    (asserts! (or (is-eq (get status booking) STATUS-CONFIRMED)
                  (is-eq (get status booking) STATUS-ACTIVE))
              ERR-INVALID-STATUS)
    (asserts! (not (get complied rider-item)) ERR-RIDER-ALREADY-SET)

    (map-set riders
      { booking-id: booking-id, rider-id: rider-id }
      (merge rider-item { complied: true })
    )
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; activate-event
;; Venue calls this when the doors open / show day arrives.
;; Requires all rider items to be complied first (if any exist).
;; ------------------------------------------------------------------
(define-public (activate-event (booking-id uint))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get venue booking)) ERR-NOT-VENUE)
    (asserts! (is-eq (get status booking) STATUS-CONFIRMED) ERR-INVALID-STATUS)
    (asserts! (<= stacks-block-height (get activate-deadline booking))
              ERR-DEADLINE-PASSED)

    ;; All riders must be complied before activation (or there are none)
    (asserts! (or (is-eq (get rider-count booking) u0)
                  (all-riders-complied booking-id))
              ERR-NOT-AUTHORIZED)

    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        status:          STATUS-ACTIVE,
        riders-complied: true
      })
    )
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; complete-event
;; Called by the venue after the performance ends to signal success
;; and open the payout window for the performer.
;; ------------------------------------------------------------------
(define-public (complete-event (booking-id uint))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get venue booking)) ERR-NOT-VENUE)
    (asserts! (is-eq (get status booking) STATUS-ACTIVE) ERR-INVALID-STATUS)
    (asserts! (<= stacks-block-height (get complete-deadline booking))
              ERR-DEADLINE-PASSED)

    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        status:       STATUS-COMPLETED,
        completed-at: stacks-block-height
      })
    )
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; release-payout
;; Performer calls this after completion to collect their earnings.
;; Platform fee is deducted and the net is sent to the performer.
;; ------------------------------------------------------------------
(define-public (release-payout (booking-id uint))
  (let (
    (booking  (unwrap! (map-get? bookings { booking-id: booking-id })
                       ERR-BOOKING-NOT-FOUND))
    (escrow   (get escrow-balance booking))
    (fee      (compute-platform-fee escrow))
    (payout   (- escrow fee))
  )
    (asserts! (is-eq tx-sender (get performer booking)) ERR-NOT-PERFORMER)
    (asserts! (is-eq (get status booking) STATUS-COMPLETED) ERR-INVALID-STATUS)
    (asserts! (> payout u0) ERR-INVALID-AMOUNT)

    ;; Send net payout to performer
    (try! (as-contract (stx-transfer? payout tx-sender (get performer booking))))

    ;; Accumulate platform fee
    (var-set platform-fees-collected
             (+ (var-get platform-fees-collected) fee))

    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        escrow-balance: u0,
        status:         STATUS-PAID
      })
    )
    (ok payout)
  )
)

;; ------------------------------------------------------------------
;; cancel-booking
;; Either party may cancel while the booking is PENDING (no funds held).
;; Once CONFIRMED (deposit held), only the venue may cancel; the deposit
;; is refunded in full to the performer.
;; ------------------------------------------------------------------
(define-public (cancel-booking (booking-id uint))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
    (status  (get status booking))
  )
    ;; Only venue or performer
    (asserts! (or (is-eq tx-sender (get venue booking))
                  (is-eq tx-sender (get performer booking)))
              ERR-NOT-AUTHORIZED)
    ;; Can cancel only in pending or confirmed states
    (asserts! (or (is-eq status STATUS-PENDING)
                  (is-eq status STATUS-CONFIRMED))
              ERR-INVALID-STATUS)

    ;; If deposit is held, refund to performer
    (if (is-eq status STATUS-CONFIRMED)
      (try! (as-contract
               (stx-transfer? (get escrow-balance booking)
                              tx-sender
                              (get performer booking))))
      true
    )

    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        escrow-balance: u0,
        status:         STATUS-CANCELLED
      })
    )
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; claim-no-show-refund
;; If the performer never activated the event and the activate-deadline
;; has passed, the venue can reclaim the deposit.
;; ------------------------------------------------------------------
(define-public (claim-no-show-refund (booking-id uint))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get venue booking)) ERR-NOT-VENUE)
    (asserts! (is-eq (get status booking) STATUS-CONFIRMED) ERR-INVALID-STATUS)
    ;; activate-deadline must have passed
    (asserts! (> stacks-block-height (get activate-deadline booking))
              ERR-DEADLINE-NOT-PASSED)

    (let ((escrow (get escrow-balance booking)))
      ;; Refund deposit back to venue (performer forfeits deposit)
      (try! (as-contract (stx-transfer? escrow tx-sender (get venue booking))))

      (map-set bookings
        { booking-id: booking-id }
        (merge booking {
          escrow-balance: u0,
          status:         STATUS-CANCELLED
        })
      )
      (ok escrow)
    )
  )
)

;; ------------------------------------------------------------------
;; open-dispute
;; Either party may open a dispute while the booking is CONFIRMED,
;; ACTIVE, or COMPLETED. Freezes the escrow until the owner resolves.
;; ------------------------------------------------------------------
(define-public (open-dispute (booking-id uint) (note (string-ascii 512)))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
    (status  (get status booking))
  )
    (asserts! (or (is-eq tx-sender (get venue booking))
                  (is-eq tx-sender (get performer booking)))
              ERR-NOT-AUTHORIZED)
    (asserts! (or (is-eq status STATUS-CONFIRMED)
                  (or (is-eq status STATUS-ACTIVE)
                      (is-eq status STATUS-COMPLETED)))
              ERR-INVALID-STATUS)

    (map-set dispute-notes
      { booking-id: booking-id }
      {
        note:         note,
        submitted-by: tx-sender,
        submitted-at: stacks-block-height
      }
    )

    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        status:            STATUS-DISPUTED,
        dispute-initiator: (some tx-sender)
      })
    )
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; resolve-dispute
;; Only the contract owner (platform) may resolve disputes.
;; award-venue: if true, funds go to venue; if false, funds go to performer.
;; A platform fee is still deducted on performer awards.
;; ------------------------------------------------------------------
(define-public (resolve-dispute (booking-id uint) (award-venue bool))
  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
    (escrow  (get escrow-balance booking))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status booking) STATUS-DISPUTED) ERR-INVALID-STATUS)
    (asserts! (> escrow u0) ERR-INVALID-AMOUNT)

    (if award-venue
      ;; Full escrow returned to venue
      (begin
        (try! (as-contract
                 (stx-transfer? escrow tx-sender (get venue booking))))
        (map-set bookings
          { booking-id: booking-id }
          (merge booking {
            escrow-balance: u0,
            status:         STATUS-CANCELLED
          })
        )
        (ok escrow)
      )
      ;; Net payout to performer, fee to platform
      (let (
        (fee    (compute-platform-fee escrow))
        (payout (- escrow fee))
      )
        (try! (as-contract
                 (stx-transfer? payout tx-sender (get performer booking))))
        (var-set platform-fees-collected
                 (+ (var-get platform-fees-collected) fee))
        (map-set bookings
          { booking-id: booking-id }
          (merge booking {
            escrow-balance: u0,
            status:         STATUS-PAID
          })
        )
        (ok payout)
      )
    )
  )
)

;; ------------------------------------------------------------------
;; withdraw-platform-fees
;; Contract owner withdraws accumulated platform fees.
;; ------------------------------------------------------------------
(define-public (withdraw-platform-fees (recipient principal))
  (let ((fees (var-get platform-fees-collected)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> fees u0) ERR-NO-FEES-TO-WITHDRAW)

    (try! (as-contract (stx-transfer? fees tx-sender recipient)))
    (var-set platform-fees-collected u0)
    (ok fees)
  )
)

;; ------------------------------------------------------------------
;; update-booking-deadlines
;; Venue may reschedule deadlines before the show goes live.
;; Both activate-deadline and complete-deadline must be in the future.
;; ------------------------------------------------------------------
(define-public (update-booking-deadlines
    (booking-id      uint)
    (new-activate-dl uint)
    (new-complete-dl uint))

  (let (
    (booking (unwrap! (map-get? bookings { booking-id: booking-id })
                      ERR-BOOKING-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get venue booking)) ERR-NOT-VENUE)
    (asserts! (or (is-eq (get status booking) STATUS-PENDING)
                  (is-eq (get status booking) STATUS-CONFIRMED))
              ERR-INVALID-STATUS)
    (asserts! (> new-activate-dl
                 (+ stacks-block-height MIN-ADVANCE-BLOCKS))
              ERR-INVALID-WINDOW)
    (asserts! (> new-complete-dl new-activate-dl) ERR-INVALID-WINDOW)

    (map-set bookings
      { booking-id: booking-id }
      (merge booking {
        activate-deadline: new-activate-dl,
        complete-deadline: new-complete-dl
      })
    )
    (ok true)
  )
)
