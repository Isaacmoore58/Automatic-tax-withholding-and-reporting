;; Automatic Tax Withholding and Reporting Smart Contract
;; This contract handles tax withholding on payments and generates reports

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-tax-rate (err u101))
(define-constant err-insufficient-funds (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-period-not-found (err u105))
(define-constant err-already-reported (err u106))

;; Maximum tax rate: 50% (represented as 5000 basis points)
(define-constant max-tax-rate u5000)

;; Data Variables
(define-data-var tax-rate uint u1500) ;; 15% default tax rate (1500 basis points)
(define-data-var tax-authority principal contract-owner)
(define-data-var current-period uint u0)
(define-data-var total-tax-collected uint u0)

;; Data Maps
;; Track payments made by users
(define-map payments
    { payer: principal, payment-id: uint }
    {
        amount: uint,
        tax-withheld: uint,
        net-amount: uint,
        period: uint,
        timestamp: uint,
        reported: bool
    }
)

;; Track user payment counters
(define-map user-payment-counter principal uint)

;; Track tax collected per period
(define-map period-tax-summary
    { period: uint }
    {
        total-payments: uint,
        total-tax: uint,
        payment-count: uint,
        finalized: bool
    }
)

;; Track individual tax records per user per period
(define-map user-period-tax
    { user: principal, period: uint }
    {
        total-paid: uint,
        total-withheld: uint,
        payment-count: uint
    }
)

;; Track authorized reporters (can generate reports)
(define-map authorized-reporters principal bool)

;; Read-only functions

(define-read-only (get-tax-rate)
    (var-get tax-rate)
)

(define-read-only (get-tax-authority)
    (var-get tax-authority)
)

(define-read-only (get-current-period)
    (var-get current-period)
)

(define-read-only (get-total-tax-collected)
    (var-get total-tax-collected)
)

(define-read-only (get-payment-info (payer principal) (payment-id uint))
    (map-get? payments { payer: payer, payment-id: payment-id })
)

(define-read-only (get-user-payment-count (user principal))
    (default-to u0 (map-get? user-payment-counter user))
)

(define-read-only (get-period-summary (period uint))
    (map-get? period-tax-summary { period: period })
)

(define-read-only (get-user-period-tax (user principal) (period uint))
    (map-get? user-period-tax { user: user, period: period })
)

(define-read-only (is-authorized-reporter (reporter principal))
    (default-to false (map-get? authorized-reporters reporter))
)

(define-read-only (calculate-tax (amount uint))
    (/ (* amount (var-get tax-rate)) u10000)
)

;; Private functions

(define-private (update-period-summary (period uint) (amount uint) (tax uint))
    (let
        (
            (current-summary (default-to 
                { total-payments: u0, total-tax: u0, payment-count: u0, finalized: false }
                (map-get? period-tax-summary { period: period })
            ))
        )
        (map-set period-tax-summary
            { period: period }
            {
                total-payments: (+ (get total-payments current-summary) amount),
                total-tax: (+ (get total-tax current-summary) tax),
                payment-count: (+ (get payment-count current-summary) u1),
                finalized: (get finalized current-summary)
            }
        )
    )
)

(define-private (update-user-period-tax (user principal) (period uint) (amount uint) (tax uint))
    (let
        (
            (current-record (default-to
                { total-paid: u0, total-withheld: u0, payment-count: u0 }
                (map-get? user-period-tax { user: user, period: period })
            ))
        )
        (map-set user-period-tax
            { user: user, period: period }
            {
                total-paid: (+ (get total-paid current-record) amount),
                total-withheld: (+ (get total-withheld current-record) tax),
                payment-count: (+ (get payment-count current-record) u1)
            }
        )
    )
)

;; Public functions

;; Process payment with automatic tax withholding
(define-public (process-payment (amount uint))
    (let
        (
            (tax-amount (calculate-tax amount))
            (net-amount (- amount tax-amount))
            (payment-count (get-user-payment-count tx-sender))
            (new-payment-id (+ payment-count u1))
            (current-period-val (var-get current-period))
        )
        ;; Validate amount
        (asserts! (> amount u0) err-invalid-amount)
        
        ;; Record payment
        (map-set payments
            { payer: tx-sender, payment-id: new-payment-id }
            {
                amount: amount,
                tax-withheld: tax-amount,
                net-amount: net-amount,
                period: current-period-val,
                timestamp: stacks-block-height,
                reported: false
            }
        )
        
        ;; Update counter
        (map-set user-payment-counter tx-sender new-payment-id)
        
        ;; Update period summary
        (update-period-summary current-period-val amount tax-amount)
        
        ;; Update user period tax
        (update-user-period-tax tx-sender current-period-val amount tax-amount)
        
        ;; Update total tax collected
        (var-set total-tax-collected (+ (var-get total-tax-collected) tax-amount))
        
        (ok {
            payment-id: new-payment-id,
            gross-amount: amount,
            tax-withheld: tax-amount,
            net-amount: net-amount
        })
    )
)

;; Owner-only: Update tax rate
(define-public (set-tax-rate (new-rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-rate max-tax-rate) err-invalid-tax-rate)
        (var-set tax-rate new-rate)
        (ok true)
    )
)

;; Owner-only: Set tax authority
(define-public (set-tax-authority (new-authority principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set tax-authority new-authority)
        (ok true)
    )
)

;; Owner-only: Advance to next period
(define-public (advance-period)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set current-period (+ (var-get current-period) u1))
        (ok (var-get current-period))
    )
)

;; Owner-only: Finalize period (prevents further modifications)
(define-public (finalize-period (period uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (match (map-get? period-tax-summary { period: period })
            summary (begin
                (map-set period-tax-summary
                    { period: period }
                    (merge summary { finalized: true })
                )
                (ok true)
            )
            err-period-not-found
        )
    )
)

;; Owner-only: Authorize a reporter
(define-public (authorize-reporter (reporter principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-reporters reporter true)
        (ok true)
    )
)

;; Owner-only: Revoke reporter authorization
(define-public (revoke-reporter (reporter principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-reporters reporter false)
        (ok true)
    )
)

;; Mark payment as reported (for tax authority or authorized reporters)
(define-public (mark-payment-reported (payer principal) (payment-id uint))
    (begin
        (asserts! (or 
            (is-eq tx-sender (var-get tax-authority))
            (is-authorized-reporter tx-sender)
        ) err-unauthorized)
        
        (match (map-get? payments { payer: payer, payment-id: payment-id })
            payment (begin
                (asserts! (not (get reported payment)) err-already-reported)
                (map-set payments
                    { payer: payer, payment-id: payment-id }
                    (merge payment { reported: true })
                )
                (ok true)
            )
            err-period-not-found
        )
    )
)

;; Withdraw collected taxes (tax authority only)
(define-public (withdraw-taxes (amount uint))
    (begin
        (asserts! (is-eq tx-sender (var-get tax-authority)) err-unauthorized)
        (asserts! (<= amount (var-get total-tax-collected)) err-insufficient-funds)
        (var-set total-tax-collected (- (var-get total-tax-collected) amount))
        (ok true)
    )
)