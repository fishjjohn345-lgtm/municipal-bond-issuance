;; Municipal Bond Manager
;; Smart contract for issuing digital municipal bonds with automated payments and transparency

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-already-subscribed (err u104))
(define-constant err-subscription-closed (err u105))
(define-constant err-not-matured (err u106))
(define-constant err-already-paid (err u107))
(define-constant err-insufficient-balance (err u108))
(define-constant err-invalid-status (err u109))
(define-constant err-deadline-passed (err u110))
(define-constant err-min-not-met (err u111))

;; Data Variables
(define-data-var bond-nonce uint u0)
(define-data-var payment-nonce uint u0)

;; Bond status
(define-constant status-offering u1)
(define-constant status-active u2)
(define-constant status-matured u3)
(define-constant status-redeemed u4)
(define-constant status-cancelled u5)

;; Data Maps

;; Bond series information
(define-map bonds
    uint
    {
        issuer: principal,
        total-amount: uint,
        coupon-rate: uint, ;; in basis points (e.g., 500 = 5%)
        maturity-date: uint,
        payment-frequency: uint, ;; blocks between payments
        last-payment: uint,
        status: uint,
        issued-at: uint,
        subscription-deadline: uint,
        min-investment: uint,
        project-description: (string-ascii 256),
        total-subscribed: uint
    }
)

;; Investor holdings
(define-map holdings
    { bond-id: uint, investor: principal }
    { amount: uint, purchased-at: uint }
)

;; Bond balances (total funds held)
(define-map bond-balances
    uint
    uint
)

;; Payment history
(define-map payments
    { bond-id: uint, payment-id: uint }
    {
        amount: uint,
        payment-type: (string-ascii 20),
        paid-at: uint,
        recipients-count: uint
    }
)

;; Fund allocation tracking
(define-map fund-allocations
    { bond-id: uint, category: (string-ascii 50) }
    { amount: uint, description: (string-ascii 256) }
)

;; Project milestones
(define-map project-milestones
    { bond-id: uint, milestone-id: uint }
    {
        description: (string-ascii 256),
        completed: bool,
        completed-at: (optional uint)
    }
)

;; Investor claims tracking
(define-map payment-claims
    { bond-id: uint, payment-id: uint, investor: principal }
    { claimed: bool, amount: uint }
)

;; Read-only functions

(define-read-only (get-bond (bond-id uint))
    (map-get? bonds bond-id)
)

(define-read-only (get-holding (bond-id uint) (investor principal))
    (map-get? holdings { bond-id: bond-id, investor: investor })
)

(define-read-only (get-bond-balance (bond-id uint))
    (default-to u0 (map-get? bond-balances bond-id))
)

(define-read-only (get-payment (bond-id uint) (payment-id uint))
    (map-get? payments { bond-id: bond-id, payment-id: payment-id })
)

(define-read-only (get-fund-allocation (bond-id uint) (category (string-ascii 50)))
    (map-get? fund-allocations { bond-id: bond-id, category: category })
)

(define-read-only (get-milestone (bond-id uint) (milestone-id uint))
    (map-get? project-milestones { bond-id: bond-id, milestone-id: milestone-id })
)

(define-read-only (has-claimed-payment (bond-id uint) (payment-id uint) (investor principal))
    (default-to false
        (get claimed (map-get? payment-claims { bond-id: bond-id, payment-id: payment-id, investor: investor }))
    )
)

(define-read-only (calculate-coupon-payment (bond-id uint) (investor principal))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) (err u0)))
            (holding (unwrap! (map-get? holdings { bond-id: bond-id, investor: investor }) (err u0)))
            (investor-amount (get amount holding))
            (total-issued (get total-subscribed bond))
            (coupon-rate (get coupon-rate bond))
        )
        ;; Calculate pro-rata coupon payment
        (ok (/ (* investor-amount coupon-rate) u10000))
    )
)

(define-read-only (get-current-bond-nonce)
    (var-get bond-nonce)
)

;; Private functions

(define-private (increment-bond-nonce)
    (let ((current-nonce (var-get bond-nonce)))
        (var-set bond-nonce (+ current-nonce u1))
        current-nonce
    )
)

(define-private (increment-payment-nonce)
    (let ((current-nonce (var-get payment-nonce)))
        (var-set payment-nonce (+ current-nonce u1))
        current-nonce
    )
)

;; Public functions

;; Issue a new municipal bond
(define-public (issue-bond
    (total-amount uint)
    (coupon-rate uint)
    (maturity-blocks uint)
    (payment-frequency uint)
    (subscription-deadline uint)
    (min-investment uint)
    (project-description (string-ascii 256))
)
    (let
        (
            (bond-id (increment-bond-nonce))
            (current-height stacks-block-height)
        )
        (asserts! (> total-amount u0) err-invalid-amount)
        (asserts! (> maturity-blocks current-height) err-deadline-passed)
        (asserts! (> subscription-deadline current-height) err-deadline-passed)
        (asserts! (< subscription-deadline maturity-blocks) err-deadline-passed)
        
        ;; Create bond
        (map-set bonds bond-id {
            issuer: tx-sender,
            total-amount: total-amount,
            coupon-rate: coupon-rate,
            maturity-date: maturity-blocks,
            payment-frequency: payment-frequency,
            last-payment: current-height,
            status: status-offering,
            issued-at: current-height,
            subscription-deadline: subscription-deadline,
            min-investment: min-investment,
            project-description: project-description,
            total-subscribed: u0
        })
        
        ;; Initialize balance
        (map-set bond-balances bond-id u0)
        
        (ok bond-id)
    )
)

;; Subscribe to bond (investor buys bonds)
(define-public (subscribe-bond (bond-id uint) (amount uint))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
            (current-height stacks-block-height)
            (existing-holding (map-get? holdings { bond-id: bond-id, investor: tx-sender }))
        )
        (asserts! (is-eq (get status bond) status-offering) err-subscription-closed)
        (asserts! (<= current-height (get subscription-deadline bond)) err-deadline-passed)
        (asserts! (>= amount (get min-investment bond)) err-min-not-met)
        (asserts! (is-none existing-holding) err-already-subscribed)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Record holding
        (map-set holdings
            { bond-id: bond-id, investor: tx-sender }
            { amount: amount, purchased-at: current-height }
        )
        
        ;; Update bond totals
        (let ((new-total (+ (get total-subscribed bond) amount)))
            (map-set bonds bond-id (merge bond { total-subscribed: new-total }))
            (map-set bond-balances bond-id (+ (get-bond-balance bond-id) amount))
        )
        
        (ok true)
    )
)

;; Finalize bond issuance after subscription period
(define-public (finalize-issuance (bond-id uint))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
            (current-height stacks-block-height)
        )
        (asserts! (is-eq (get issuer bond) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status bond) status-offering) err-invalid-status)
        (asserts! (> current-height (get subscription-deadline bond)) err-subscription-closed)
        
        ;; Activate bond
        (map-set bonds bond-id (merge bond { status: status-active }))
        
        (ok true)
    )
)

;; Distribute coupon payment to all bondholders
(define-public (distribute-coupon (bond-id uint))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
            (current-height stacks-block-height)
            (payment-id (increment-payment-nonce))
        )
        (asserts! (is-eq (get issuer bond) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status bond) status-active) err-invalid-status)
        (asserts! (>= (- current-height (get last-payment bond)) (get payment-frequency bond)) err-already-paid)
        
        ;; Record payment event
        (map-set payments
            { bond-id: bond-id, payment-id: payment-id }
            {
                amount: u0, ;; Will be calculated per investor
                payment-type: "coupon",
                paid-at: current-height,
                recipients-count: u0
            }
        )
        
        ;; Update last payment time
        (map-set bonds bond-id (merge bond { last-payment: current-height }))
        
        (ok payment-id)
    )
)

;; Investor claims their coupon payment
(define-public (claim-coupon (bond-id uint) (payment-id uint))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
            (payment (unwrap! (map-get? payments { bond-id: bond-id, payment-id: payment-id }) err-not-found))
            (holding (unwrap! (map-get? holdings { bond-id: bond-id, investor: tx-sender }) err-not-found))
            (already-claimed (has-claimed-payment bond-id payment-id tx-sender))
            (coupon-amount (unwrap! (calculate-coupon-payment bond-id tx-sender) err-invalid-amount))
        )
        (asserts! (not already-claimed) err-already-paid)
        (asserts! (is-eq (get payment-type payment) "coupon") err-invalid-status)
        
        ;; Transfer coupon to investor (from issuer, not contract)
        ;; Note: In production, issuer would pre-fund the contract
        (try! (as-contract (stx-transfer? coupon-amount tx-sender (get issuer bond))))
        (try! (stx-transfer? coupon-amount (get issuer bond) tx-sender))
        
        ;; Mark as claimed
        (map-set payment-claims
            { bond-id: bond-id, payment-id: payment-id, investor: tx-sender }
            { claimed: true, amount: coupon-amount }
        )
        
        (ok coupon-amount)
    )
)

;; Repay principal at maturity
(define-public (repay-principal (bond-id uint))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
            (current-height stacks-block-height)
            (holding (unwrap! (map-get? holdings { bond-id: bond-id, investor: tx-sender }) err-not-found))
            (investment-amount (get amount holding))
        )
        (asserts! (is-eq (get status bond) status-active) err-invalid-status)
        (asserts! (>= current-height (get maturity-date bond)) err-not-matured)
        
        ;; Transfer principal back to investor
        (try! (as-contract (stx-transfer? investment-amount tx-sender tx-sender)))
        
        ;; Remove holding
        (map-delete holdings { bond-id: bond-id, investor: tx-sender })
        
        (ok investment-amount)
    )
)

;; Allocate bond proceeds to project categories
(define-public (allocate-funds
    (bond-id uint)
    (category (string-ascii 50))
    (amount uint)
    (description (string-ascii 256))
)
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
            (balance (get-bond-balance bond-id))
        )
        (asserts! (is-eq (get issuer bond) tx-sender) err-unauthorized)
        (asserts! (<= amount balance) err-insufficient-balance)
        
        ;; Record allocation
        (map-set fund-allocations
            { bond-id: bond-id, category: category }
            { amount: amount, description: description }
        )
        
        ;; Deduct from balance
        (map-set bond-balances bond-id (- balance amount))
        
        (ok true)
    )
)

;; Update project milestone
(define-public (complete-milestone
    (bond-id uint)
    (milestone-id uint)
    (description (string-ascii 256))
)
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
        )
        (asserts! (is-eq (get issuer bond) tx-sender) err-unauthorized)
        
        ;; Record milestone
        (map-set project-milestones
            { bond-id: bond-id, milestone-id: milestone-id }
            {
                description: description,
                completed: true,
                completed-at: (some stacks-block-height)
            }
        )
        
        (ok true)
    )
)

;; Cancel bond before finalization
(define-public (cancel-bond (bond-id uint))
    (let
        (
            (bond (unwrap! (map-get? bonds bond-id) err-not-found))
        )
        (asserts! (is-eq (get issuer bond) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status bond) status-offering) err-invalid-status)
        
        ;; Update status
        (map-set bonds bond-id (merge bond { status: status-cancelled }))
        
        (ok true)
    )
)

;; title: municipal-bond-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

