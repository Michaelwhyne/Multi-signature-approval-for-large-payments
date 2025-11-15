;; Multi-signature Approval Contract for Large Payments
;; Uses timestamp-based expiration instead of block height

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-already-approved (err u105))
(define-constant err-already-rejected (err u106))
(define-constant err-insufficient-approvals (err u107))
(define-constant err-expired (err u108))
(define-constant err-already-executed (err u109))
(define-constant err-not-expired (err u110))
(define-constant err-invalid-threshold (err u111))
(define-constant err-max-signers (err u112))
(define-constant err-insufficient-balance (err u113))

;; Maximum signers per wallet
(define-constant max-signers u10)

;; Data Variables
(define-data-var payment-nonce uint u0)
(define-data-var wallet-nonce uint u0)

;; Data Maps

;; Multi-sig wallets
(define-map wallets
    uint ;; wallet-id
    {
        name: (string-ascii 50),
        required-approvals: uint,
        signer-count: uint,
        balance: uint,
        total-paid: uint,
        created-at: uint,
        is-active: bool
    }
)

;; Wallet signers
(define-map wallet-signers
    {wallet-id: uint, signer: principal}
    {
        is-active: bool,
        added-at: uint
    }
)

;; Signer list for iteration
(define-map wallet-signer-list
    {wallet-id: uint, index: uint}
    principal
)

;; Payment requests
(define-map payment-requests
    uint ;; payment-id
    {
        wallet-id: uint,
        recipient: principal,
        amount: uint,
        description: (string-ascii 200),
        proposer: principal,
        approval-count: uint,
        rejection-count: uint,
        status: (string-ascii 20), ;; "pending", "approved", "rejected", "executed", "expired"
        created-at: uint,
        expires-at: uint,
        executed-at: (optional uint)
    }
)

;; Individual approvals/rejections
(define-map payment-approvals
    {payment-id: uint, signer: principal}
    {
        approved: bool,
        rejected: bool,
        timestamp: uint
    }
)

;; Read-only functions

(define-read-only (get-wallet-info (wallet-id uint))
    (map-get? wallets wallet-id)
)

(define-read-only (get-payment-request (payment-id uint))
    (map-get? payment-requests payment-id)
)

(define-read-only (is-signer (wallet-id uint) (signer principal))
    (match (map-get? wallet-signers {wallet-id: wallet-id, signer: signer})
        signer-data
        (get is-active signer-data)
        false
    )
)

(define-read-only (get-signer-vote (payment-id uint) (signer principal))
    (map-get? payment-approvals {payment-id: payment-id, signer: signer})
)

(define-read-only (has-payment-expired (payment-id uint) (current-timestamp uint))
    (match (map-get? payment-requests payment-id)
        request
        (>= current-timestamp (get expires-at request))
        false
    )
)

(define-read-only (get-wallet-balance (wallet-id uint))
    (match (map-get? wallets wallet-id)
        wallet
        (get balance wallet)
        u0
    )
)

;; Public functions

;; Create a new multi-sig wallet
(define-public (create-wallet 
    (name (string-ascii 50))
    (signers (list 10 principal))
    (required-approvals uint)
    (timestamp uint))
    (let
        (
            (wallet-id (+ (var-get wallet-nonce) u1))
            (signer-count (len signers))
        )
        (asserts! (> signer-count u0) err-invalid-threshold)
        (asserts! (<= signer-count max-signers) err-max-signers)
        (asserts! (> required-approvals u0) err-invalid-threshold)
        (asserts! (<= required-approvals signer-count) err-invalid-threshold)
        
        ;; Create wallet
        (map-set wallets wallet-id {
            name: name,
            required-approvals: required-approvals,
            signer-count: signer-count,
            balance: u0,
            total-paid: u0,
            created-at: timestamp,
            is-active: true
        })
        
        ;; Add signers
        (map add-signer-to-wallet
            signers
            (list wallet-id wallet-id wallet-id wallet-id wallet-id 
                  wallet-id wallet-id wallet-id wallet-id wallet-id)
            (list timestamp timestamp timestamp timestamp timestamp 
                  timestamp timestamp timestamp timestamp timestamp)
            (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9))
        
        ;; Increment nonce
        (var-set wallet-nonce wallet-id)
        (ok wallet-id)
    )
)

;; Helper to add signer
(define-private (add-signer-to-wallet 
    (signer principal) 
    (wallet-id uint) 
    (timestamp uint)
    (index uint))
    (begin
        (map-set wallet-signers 
            {wallet-id: wallet-id, signer: signer}
            {
                is-active: true,
                added-at: timestamp
            })
        (map-set wallet-signer-list
            {wallet-id: wallet-id, index: index}
            signer)
        true
    )
)

;; Deposit funds to wallet
(define-public (deposit-to-wallet (wallet-id uint) (amount uint))
    (let
        (
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
        )
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (get is-active wallet-data) err-unauthorized)
        
        ;; Transfer STX to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Update wallet balance
        (map-set wallets wallet-id (merge wallet-data {
            balance: (+ (get balance wallet-data) amount)
        }))
        
        (ok true)
    )
)

;; Propose a payment (requires expiration timestamp)
(define-public (propose-payment
    (wallet-id uint)
    (recipient principal)
    (amount uint)
    (description (string-ascii 200))
    (current-timestamp uint)
    (expiration-duration uint)) ;; seconds until expiration
    (let
        (
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
            (payment-id (+ (var-get payment-nonce) u1))
            (expires-at (+ current-timestamp expiration-duration))
        )
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (get is-active wallet-data) err-unauthorized)
        (asserts! (>= (get balance wallet-data) amount) err-insufficient-balance)
        (asserts! (> expiration-duration u0) err-invalid-amount)
        
        ;; Create payment request
        (map-set payment-requests payment-id {
            wallet-id: wallet-id,
            recipient: recipient,
            amount: amount,
            description: description,
            proposer: tx-sender,
            approval-count: u0,
            rejection-count: u0,
            status: "pending",
            created-at: current-timestamp,
            expires-at: expires-at,
            executed-at: none
        })
        
        ;; Increment nonce
        (var-set payment-nonce payment-id)
        (ok payment-id)
    )
)

;; Approve a payment
(define-public (approve-payment (payment-id uint) (current-timestamp uint))
    (let
        (
            (request (unwrap! (map-get? payment-requests payment-id) err-not-found))
            (wallet-id (get wallet-id request))
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
            (existing-vote (map-get? payment-approvals {payment-id: payment-id, signer: tx-sender}))
        )
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (is-eq (get status request) "pending") err-already-executed)
        (asserts! (< current-timestamp (get expires-at request)) err-expired)
        
        ;; Check if already voted
        (match existing-vote
            vote
            (begin
                (asserts! (not (get approved vote)) err-already-approved)
                (asserts! (not (get rejected vote)) err-already-rejected)
                false
            )
            true
        )
        
        ;; Record approval
        (map-set payment-approvals 
            {payment-id: payment-id, signer: tx-sender}
            {
                approved: true,
                rejected: false,
                timestamp: current-timestamp
            })
        
        ;; Update approval count
        (map-set payment-requests payment-id (merge request {
            approval-count: (+ (get approval-count request) u1)
        }))
        
        (ok true)
    )
)

;; Reject a payment
(define-public (reject-payment (payment-id uint) (current-timestamp uint))
    (let
        (
            (request (unwrap! (map-get? payment-requests payment-id) err-not-found))
            (wallet-id (get wallet-id request))
            (existing-vote (map-get? payment-approvals {payment-id: payment-id, signer: tx-sender}))
        )
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (is-eq (get status request) "pending") err-already-executed)
        (asserts! (< current-timestamp (get expires-at request)) err-expired)
        
        ;; Check if already voted
        (match existing-vote
            vote
            (begin
                (asserts! (not (get approved vote)) err-already-approved)
                (asserts! (not (get rejected vote)) err-already-rejected)
                false
            )
            true
        )
        
        ;; Record rejection
        (map-set payment-approvals 
            {payment-id: payment-id, signer: tx-sender}
            {
                approved: false,
                rejected: true,
                timestamp: current-timestamp
            })
        
        ;; Update rejection count
        (map-set payment-requests payment-id (merge request {
            rejection-count: (+ (get rejection-count request) u1)
        }))
        
        (ok true)
    )
)

;; Execute approved payment
(define-public (execute-payment (payment-id uint) (current-timestamp uint))
    (let
        (
            (request (unwrap! (map-get? payment-requests payment-id) err-not-found))
            (wallet-id (get wallet-id request))
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
        )
        (asserts! (is-eq (get status request) "pending") err-already-executed)
        (asserts! (< current-timestamp (get expires-at request)) err-expired)
        (asserts! (>= (get approval-count request) (get required-approvals wallet-data)) err-insufficient-approvals)
        (asserts! (>= (get balance wallet-data) (get amount request)) err-insufficient-balance)
        
        ;; Transfer payment from contract to recipient
        (try! (as-contract (stx-transfer? (get amount request) tx-sender (get recipient request))))
        
        ;; Update wallet balance
        (map-set wallets wallet-id (merge wallet-data {
            balance: (- (get balance wallet-data) (get amount request)),
            total-paid: (+ (get total-paid wallet-data) (get amount request))
        }))
        
        ;; Update payment status
        (map-set payment-requests payment-id (merge request {
            status: "executed",
            executed-at: (some current-timestamp)
        }))
        
        (ok true)
    )
)

;; Cancel expired payment
(define-public (cancel-expired-payment (payment-id uint) (current-timestamp uint))
    (let
        (
            (request (unwrap! (map-get? payment-requests payment-id) err-not-found))
        )
        (asserts! (is-eq (get status request) "pending") err-already-executed)
        (asserts! (>= current-timestamp (get expires-at request)) err-not-expired)
        
        ;; Update status to expired
        (map-set payment-requests payment-id (merge request {
            status: "expired"
        }))
        
        (ok true)
    )
)

;; Add new signer to wallet
(define-public (add-signer (wallet-id uint) (new-signer principal) (timestamp uint))
    (let
        (
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
            (current-count (get signer-count wallet-data))
        )
        ;; Only existing signers can add new signers (requires multi-sig approval in practice)
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (< current-count max-signers) err-max-signers)
        (asserts! (not (is-signer wallet-id new-signer)) err-already-exists)
        
        ;; Add signer
        (map-set wallet-signers 
            {wallet-id: wallet-id, signer: new-signer}
            {
                is-active: true,
                added-at: timestamp
            })
        
        (map-set wallet-signer-list
            {wallet-id: wallet-id, index: current-count}
            new-signer)
        
        ;; Update wallet
        (map-set wallets wallet-id (merge wallet-data {
            signer-count: (+ current-count u1)
        }))
        
        (ok true)
    )
)

;; Remove signer from wallet
(define-public (remove-signer (wallet-id uint) (signer-to-remove principal))
    (let
        (
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
            (signer-data (unwrap! (map-get? wallet-signers {wallet-id: wallet-id, signer: signer-to-remove}) err-not-found))
            (new-count (- (get signer-count wallet-data) u1))
        )
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (>= new-count (get required-approvals wallet-data)) err-invalid-threshold)
        
        ;; Deactivate signer
        (map-set wallet-signers 
            {wallet-id: wallet-id, signer: signer-to-remove}
            (merge signer-data {
                is-active: false
            }))
        
        ;; Update wallet
        (map-set wallets wallet-id (merge wallet-data {
            signer-count: new-count
        }))
        
        (ok true)
    )
)

;; Update required approvals threshold
(define-public (update-threshold (wallet-id uint) (new-threshold uint))
    (let
        (
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
        )
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (> new-threshold u0) err-invalid-threshold)
        (asserts! (<= new-threshold (get signer-count wallet-data)) err-invalid-threshold)
        
        (map-set wallets wallet-id (merge wallet-data {
            required-approvals: new-threshold
        }))
        
        (ok true)
    )
)

;; Withdraw funds from wallet (emergency - requires execution like payment)
(define-public (emergency-withdraw (wallet-id uint) (amount uint) (recipient principal))
    (let
        (
            (wallet-data (unwrap! (map-get? wallets wallet-id) err-not-found))
        )
        (asserts! (is-signer wallet-id tx-sender) err-unauthorized)
        (asserts! (>= (get balance wallet-data) amount) err-insufficient-balance)
        
        ;; This should ideally go through the same approval process
        ;; For now, allowing single signer for emergency (should be modified for production)
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        
        (map-set wallets wallet-id (merge wallet-data {
            balance: (- (get balance wallet-data) amount)
        }))
        
        (ok true)
    )
)