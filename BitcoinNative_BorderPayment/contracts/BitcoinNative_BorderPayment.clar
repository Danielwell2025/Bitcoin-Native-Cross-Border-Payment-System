;; Bitcoin-Native Cross-Border Payment System
;; A decentralized payment system for international transfers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-payment-locked (err u105))
(define-constant err-payment-expired (err u106))
(define-constant err-invalid-amount (err u107))
(define-constant err-already-completed (err u108))
(define-constant err-not-recipient (err u109))
(define-constant err-already-refunded (err u110))

;; Payment statuses
(define-constant status-pending u1)
(define-constant status-completed u2)
(define-constant status-refunded u3)
(define-constant status-disputed u4)

;; Data Variables
(define-data-var payment-counter uint u0)
(define-data-var platform-fee-percentage uint u50) ;; 0.5% (50 basis points)
(define-data-var accumulated-fees uint u0)
(define-data-var paused bool false)
(define-data-var current-timestamp uint u0) ;; Manual timestamp tracker

;; Data Maps
(define-map payments
    uint
    {
        sender: principal,
        recipient: principal,
        amount: uint,
        fee: uint,
        currency-code: (string-ascii 3),
        exchange-rate: uint,
        status: uint,
        created-at: uint,
        unlock-after-blocks: uint,
        memo: (string-utf8 256),
        completed-at: (optional uint)
    }
)

(define-map user-balances
    principal
    uint
)

(define-map user-payment-history
    principal
    (list 100 uint)
)

(define-map exchange-rates
    (string-ascii 3)
    uint
)

(define-map trusted-oracles
    principal
    bool
)

(define-map dispute-records
    uint
    {
        disputed-by: principal,
        reason: (string-utf8 256),
        disputed-at: uint,
        resolved: bool
    }
)

;; Private Functions
(define-private (calculate-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-private (add-to-history (user principal) (payment-id uint))
    (let
        (
            (current-history (default-to (list) (map-get? user-payment-history user)))
        )
        (map-set user-payment-history user (unwrap-panic (as-max-len? (append current-history payment-id) u100)))
    )
)

;; Read-Only Functions
(define-read-only (get-payment (payment-id uint))
    (ok (map-get? payments payment-id))
)

(define-read-only (get-user-balance (user principal))
    (ok (default-to u0 (map-get? user-balances user)))
)

(define-read-only (get-payment-count)
    (ok (var-get payment-counter))
)

(define-read-only (get-exchange-rate (currency (string-ascii 3)))
    (ok (map-get? exchange-rates currency))
)

(define-read-only (get-platform-fee-percentage)
    (ok (var-get platform-fee-percentage))
)

(define-read-only (get-accumulated-fees)
    (ok (var-get accumulated-fees))
)

(define-read-only (get-user-payment-history (user principal))
    (ok (map-get? user-payment-history user))
)

(define-read-only (is-oracle (user principal))
    (ok (default-to false (map-get? trusted-oracles user)))
)

(define-read-only (get-dispute (payment-id uint))
    (ok (map-get? dispute-records payment-id))
)

(define-read-only (is-paused)
    (ok (var-get paused))
)

(define-read-only (get-current-timestamp)
    (ok (var-get current-timestamp))
)

(define-read-only (is-payment-unlocked (payment-id uint))
    (match (map-get? payments payment-id)
        payment
        (let
            (
                (unlock-time (+ (get created-at payment) (get unlock-after-blocks payment)))
                (current-time (var-get current-timestamp))
            )
            (ok (>= current-time unlock-time))
        )
        (ok false)
    )
)

;; Public Functions

;; Update timestamp (can be called by anyone or automated)
(define-public (update-timestamp (new-timestamp uint))
    (begin
        (asserts! (>= new-timestamp (var-get current-timestamp)) err-invalid-amount)
        (var-set current-timestamp new-timestamp)
        (ok true)
    )
)

;; Deposit funds to user balance
(define-public (deposit (amount uint))
    (begin
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (not (var-get paused)) err-payment-locked)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set user-balances 
            tx-sender 
            (+ (default-to u0 (map-get? user-balances tx-sender)) amount)
        )
        (ok true)
    )
)

;; Withdraw funds from user balance
(define-public (withdraw (amount uint))
    (let
        (
            (balance (default-to u0 (map-get? user-balances tx-sender)))
        )
        (asserts! (>= balance amount) err-insufficient-balance)
        (asserts! (not (var-get paused)) err-payment-locked)
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        (map-set user-balances tx-sender (- balance amount))
        (ok true)
    )
)

;; Create a new cross-border payment
(define-public (create-payment 
    (recipient principal)
    (amount uint)
    (currency-code (string-ascii 3))
    (unlock-after-blocks uint)
    (memo (string-utf8 256))
)
    (let
        (
            (payment-id (+ (var-get payment-counter) u1))
            (fee (calculate-fee amount))
            (total-amount (+ amount fee))
            (sender-balance (default-to u0 (map-get? user-balances tx-sender)))
            (rate (default-to u100000000 (map-get? exchange-rates currency-code)))
            (current-time (var-get current-timestamp))
        )
        (asserts! (not (var-get paused)) err-payment-locked)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= sender-balance total-amount) err-insufficient-balance)
        
        ;; Deduct from sender balance
        (map-set user-balances tx-sender (- sender-balance total-amount))
        
        ;; Accumulate fees
        (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
        
        ;; Create payment record
        (map-set payments payment-id
            {
                sender: tx-sender,
                recipient: recipient,
                amount: amount,
                fee: fee,
                currency-code: currency-code,
                exchange-rate: rate,
                status: status-pending,
                created-at: current-time,
                unlock-after-blocks: unlock-after-blocks,
                memo: memo,
                completed-at: none
            }
        )
        
        ;; Update counter and history
        (var-set payment-counter payment-id)
        (add-to-history tx-sender payment-id)
        (add-to-history recipient payment-id)
        
        (ok payment-id)
    )
)

;; Complete payment (recipient claims funds)
(define-public (complete-payment (payment-id uint))
    (let
        (
            (payment (unwrap! (map-get? payments payment-id) err-not-found))
            (current-time (var-get current-timestamp))
            (unlock-time (+ (get created-at payment) (get unlock-after-blocks payment)))
        )
        (asserts! (not (var-get paused)) err-payment-locked)
        (asserts! (is-eq tx-sender (get recipient payment)) err-not-recipient)
        (asserts! (is-eq (get status payment) status-pending) err-already-completed)
        (asserts! (>= current-time unlock-time) err-payment-locked)
        
        ;; Transfer amount to recipient balance
        (map-set user-balances 
            (get recipient payment)
            (+ (default-to u0 (map-get? user-balances (get recipient payment))) (get amount payment))
        )
        
        ;; Update payment status
        (map-set payments payment-id
            (merge payment {
                status: status-completed,
                completed-at: (some current-time)
            })
        )
        
        (ok true)
    )
)

;; Refund payment (sender cancels if still locked)
(define-public (refund-payment (payment-id uint))
    (let
        (
            (payment (unwrap! (map-get? payments payment-id) err-not-found))
            (current-time (var-get current-timestamp))
            (unlock-time (+ (get created-at payment) (get unlock-after-blocks payment)))
        )
        (asserts! (not (var-get paused)) err-payment-locked)
        (asserts! (is-eq tx-sender (get sender payment)) err-unauthorized)
        (asserts! (is-eq (get status payment) status-pending) err-already-completed)
        (asserts! (< current-time unlock-time) err-payment-expired)
        
        ;; Return amount to sender (fee is non-refundable)
        (map-set user-balances 
            (get sender payment)
            (+ (default-to u0 (map-get? user-balances (get sender payment))) (get amount payment))
        )
        
        ;; Update payment status
        (map-set payments payment-id
            (merge payment { status: status-refunded })
        )
        
        (ok true)
    )
)

;; Dispute a payment
(define-public (dispute-payment (payment-id uint) (reason (string-utf8 256)))
    (let
        (
            (payment (unwrap! (map-get? payments payment-id) err-not-found))
            (current-time (var-get current-timestamp))
        )
        (asserts! (not (var-get paused)) err-payment-locked)
        (asserts! (or 
            (is-eq tx-sender (get sender payment))
            (is-eq tx-sender (get recipient payment))
        ) err-unauthorized)
        (asserts! (is-eq (get status payment) status-pending) err-already-completed)
        
        ;; Create dispute record
        (map-set dispute-records payment-id
            {
                disputed-by: tx-sender,
                reason: reason,
                disputed-at: current-time,
                resolved: false
            }
        )
        
        ;; Update payment status
        (map-set payments payment-id
            (merge payment { status: status-disputed })
        )
        
        (ok true)
    )
)

;; Oracle Functions

;; Add trusted oracle (owner only)
(define-public (add-oracle (oracle principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set trusted-oracles oracle true)
        (ok true)
    )
)

;; Remove oracle (owner only)
(define-public (remove-oracle (oracle principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set trusted-oracles oracle false)
        (ok true)
    )
)

;; Update exchange rate (oracle only)
(define-public (update-exchange-rate (currency (string-ascii 3)) (rate uint))
    (begin
        (asserts! (default-to false (map-get? trusted-oracles tx-sender)) err-unauthorized)
        (asserts! (> rate u0) err-invalid-amount)
        (map-set exchange-rates currency rate)
        (ok true)
    )
)

;; Admin Functions

;; Update platform fee (owner only)
(define-public (set-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-amount) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

;; Withdraw accumulated fees (owner only)
(define-public (withdraw-fees (amount uint))
    (let
        (
            (fees (var-get accumulated-fees))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount fees) err-insufficient-balance)
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (var-set accumulated-fees (- fees amount))
        (ok true)
    )
)

;; Pause/unpause contract (owner only)
(define-public (set-paused (pause bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set paused pause)
        (ok true)
    )
)

;; Resolve dispute (owner only)
(define-public (resolve-dispute (payment-id uint) (refund-sender bool))
    (let
        (
            (payment (unwrap! (map-get? payments payment-id) err-not-found))
            (dispute (unwrap! (map-get? dispute-records payment-id) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-eq (get status payment) status-disputed) err-not-found)
        
        (if refund-sender
            ;; Refund to sender
            (begin
                (map-set user-balances 
                    (get sender payment)
                    (+ (default-to u0 (map-get? user-balances (get sender payment))) (get amount payment))
                )
                (map-set payments payment-id (merge payment { status: status-refunded }))
            )
            ;; Release to recipient
            (begin
                (map-set user-balances 
                    (get recipient payment)
                    (+ (default-to u0 (map-get? user-balances (get recipient payment))) (get amount payment))
                )
                (map-set payments payment-id (merge payment { status: status-completed }))
            )
        )
        
        ;; Mark dispute as resolved
        (map-set dispute-records payment-id
            (merge dispute { resolved: true })
        )
        
        (ok true)
    )
)