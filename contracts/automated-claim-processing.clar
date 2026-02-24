;; Automated Claim Processing Contract
;; Manages insurance policies, premium collection, and automated claim payouts

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-unauthorized (err u201))
(define-constant err-invalid-policy (err u202))
(define-constant err-policy-expired (err u203))
(define-constant err-policy-not-active (err u204))
(define-constant err-insufficient-funds (err u205))
(define-constant err-claim-already-paid (err u206))
(define-constant err-invalid-coverage (err u207))
(define-constant err-premium-too-low (err u208))

;; Minimum premium amounts (in microSTX)
(define-constant min-premium-drought u1000000)
(define-constant min-premium-flood u1500000)
(define-constant min-premium-combined u2000000)

;; Coverage multipliers for payout calculation
(define-constant drought-multiplier u3)
(define-constant flood-multiplier u4)
(define-constant combined-multiplier u5)

;; Data Variables
(define-data-var contract-admin principal tx-sender)
(define-data-var policy-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-claims-paid uint u0)
(define-data-var contract-balance uint u0)

;; Data Maps

;; Store insurance policies
(define-map policies
  uint
  {
    policy-holder: principal,
    location-id: (string-ascii 50),
    coverage-type: (string-ascii 20),
    premium-paid: uint,
    coverage-amount: uint,
    start-block: uint,
    end-block: uint,
    active: bool,
    claim-paid: bool
  }
)

;; Track policy holder information
(define-map policy-holders
  principal
  {
    total-policies: uint,
    active-policies: uint,
    total-premiums-paid: uint,
    total-claims-received: uint,
    registration-block: uint
  }
)

;; Store claim information
(define-map claims
  uint
  {
    policy-id: uint,
    claimant: principal,
    claim-amount: uint,
    weather-event-id: uint,
    event-type: (string-ascii 20),
    trigger-value: uint,
    claim-block: uint,
    paid: bool,
    payout-block: (optional uint)
  }
)

;; Track policies by location for event matching
(define-map location-policies
  { location-id: (string-ascii 50), policy-id: uint }
  { exists: bool }
)

;; Private Functions

(define-private (is-policy-active (policy-id uint))
  (match (map-get? policies policy-id)
    policy (and (get active policy) (not (get claim-paid policy)))
    false
  )
)

(define-private (is-policy-valid-period (policy-id uint) (current-block uint))
  (match (map-get? policies policy-id)
    policy (and (>= current-block (get start-block policy)) 
                (<= current-block (get end-block policy)))
    false
  )
)

(define-private (calculate-coverage-amount (premium uint) (coverage-type (string-ascii 20)))
  (if (is-eq coverage-type "drought")
    (* premium drought-multiplier)
    (if (is-eq coverage-type "flood")
      (* premium flood-multiplier)
      (if (is-eq coverage-type "combined")
        (* premium combined-multiplier)
        u0
      )
    )
  )
)

(define-private (validate-coverage-type (coverage-type (string-ascii 20)))
  (or
    (is-eq coverage-type "drought")
    (or
      (is-eq coverage-type "flood")
      (is-eq coverage-type "combined")
    )
  )
)

(define-private (validate-premium (premium uint) (coverage-type (string-ascii 20)))
  (if (is-eq coverage-type "drought")
    (>= premium min-premium-drought)
    (if (is-eq coverage-type "flood")
      (>= premium min-premium-flood)
      (if (is-eq coverage-type "combined")
        (>= premium min-premium-combined)
        false
      )
    )
  )
)

(define-private (update-contract-balance (amount uint) (add bool))
  (if add
    (var-set contract-balance (+ (var-get contract-balance) amount))
    (var-set contract-balance (- (var-get contract-balance) amount))
  )
)

;; Public Functions

;; Register as a policy holder
(define-public (register-policy-holder)
  (let
    (
      (holder tx-sender)
    )
    (ok (map-set policy-holders holder
      {
        total-policies: u0,
        active-policies: u0,
        total-premiums-paid: u0,
        total-claims-received: u0,
        registration-block: burn-block-height
      }
    ))
  )
)

;; Purchase an insurance policy
(define-public (purchase-policy
  (location (string-ascii 50))
  (coverage-type (string-ascii 20))
  (premium uint)
  (duration-blocks uint)
)
  (let
    (
      (policy-id (+ (var-get policy-counter) u1))
      (holder tx-sender)
      (coverage-amount (calculate-coverage-amount premium coverage-type))
      (end-block (+ burn-block-height duration-blocks))
    )
    ;; Validations
    (asserts! (validate-coverage-type coverage-type) err-invalid-coverage)
    (asserts! (validate-premium premium coverage-type) err-premium-too-low)
    (asserts! (> duration-blocks u0) err-invalid-policy)
    
    ;; Transfer premium from holder to contract
    (try! (stx-transfer? premium holder (as-contract tx-sender)))
    
    ;; Create policy
    (map-set policies policy-id
      {
        policy-holder: holder,
        location-id: location,
        coverage-type: coverage-type,
        premium-paid: premium,
        coverage-amount: coverage-amount,
        start-block: burn-block-height,
        end-block: end-block,
        active: true,
        claim-paid: false
      }
    )
    
    ;; Update location tracking
    (map-set location-policies
      { location-id: location, policy-id: policy-id }
      { exists: true }
    )
    
    ;; Update policy holder stats
    (unwrap! (match (map-get? policy-holders holder)
      holder-data
        (begin
          (map-set policy-holders holder
            {
              total-policies: (+ (get total-policies holder-data) u1),
              active-policies: (+ (get active-policies holder-data) u1),
              total-premiums-paid: (+ (get total-premiums-paid holder-data) premium),
              total-claims-received: (get total-claims-received holder-data),
              registration-block: (get registration-block holder-data)
            }
          )
          (ok true)
        )
      (register-policy-holder)
    ) err-unauthorized)
    
    ;; Update contract statistics
    (var-set policy-counter policy-id)
    (var-set total-premiums-collected (+ (var-get total-premiums-collected) premium))
    (update-contract-balance premium true)
    
    (ok policy-id)
  )
)

;; Submit a claim based on weather event
(define-public (submit-claim (policy-id uint) (weather-event-id uint) (event-type (string-ascii 20)) (trigger-value uint))
  (let
    (
      (claim-id (+ (var-get claim-counter) u1))
      (claimant tx-sender)
    )
    ;; Get policy and validate
    (match (map-get? policies policy-id)
      policy
        (begin
          ;; Validations
          (asserts! (is-eq (get policy-holder policy) claimant) err-unauthorized)
          (asserts! (is-policy-active policy-id) err-policy-not-active)
          (asserts! (is-policy-valid-period policy-id burn-block-height) err-policy-expired)
          (asserts! (not (get claim-paid policy)) err-claim-already-paid)
          
          ;; Verify coverage type matches event type
          (asserts! 
            (or 
              (is-eq (get coverage-type policy) event-type)
              (is-eq (get coverage-type policy) "combined")
            )
            err-invalid-coverage
          )
          
          ;; Create claim
          (map-set claims claim-id
            {
              policy-id: policy-id,
              claimant: claimant,
              claim-amount: (get coverage-amount policy),
              weather-event-id: weather-event-id,
              event-type: event-type,
              trigger-value: trigger-value,
              claim-block: burn-block-height,
              paid: false,
              payout-block: none
            }
          )
          
          (var-set claim-counter claim-id)
          (ok claim-id)
        )
      err-invalid-policy
    )
  )
)

;; Process and pay claim (automated or admin triggered)
(define-public (process-claim (claim-id uint))
  (let
    (
      (processor tx-sender)
    )
    (match (map-get? claims claim-id)
      claim
        (begin
          ;; Check if already paid
          (asserts! (not (get paid claim)) err-claim-already-paid)
          
          ;; Get policy
          (match (map-get? policies (get policy-id claim))
            policy
              (let
                (
                  (payout-amount (get claim-amount claim))
                  (claimant (get claimant claim))
                )
                ;; Ensure sufficient contract balance
                (asserts! (>= (var-get contract-balance) payout-amount) err-insufficient-funds)
                
                ;; Transfer payout to claimant
                (try! (as-contract (stx-transfer? payout-amount tx-sender claimant)))
                
                ;; Update claim as paid
                (map-set claims claim-id
                  (merge claim { paid: true, payout-block: (some burn-block-height) })
                )
                
                ;; Update policy
                (map-set policies (get policy-id claim)
                  (merge policy { claim-paid: true, active: false })
                )
                
                ;; Update statistics
                (var-set total-claims-paid (+ (var-get total-claims-paid) payout-amount))
                (update-contract-balance payout-amount false)
                
                ;; Update policy holder stats
                (match (map-get? policy-holders claimant)
                  holder-data
                    (map-set policy-holders claimant
                      (merge holder-data 
                        {
                          active-policies: (- (get active-policies holder-data) u1),
                          total-claims-received: (+ (get total-claims-received holder-data) payout-amount)
                        }
                      )
                    )
                  true
                )
                
                (ok payout-amount)
              )
            err-invalid-policy
          )
        )
      err-invalid-policy
    )
  )
)

;; Cancel policy (before expiration, partial refund)
(define-public (cancel-policy (policy-id uint))
  (match (map-get? policies policy-id)
    policy
      (begin
        (asserts! (is-eq tx-sender (get policy-holder policy)) err-unauthorized)
        (asserts! (get active policy) err-policy-not-active)
        (asserts! (not (get claim-paid policy)) err-claim-already-paid)
        
        (let
          (
            (refund-amount (/ (get premium-paid policy) u2))
          )
          ;; Transfer refund
          (try! (as-contract (stx-transfer? refund-amount tx-sender (get policy-holder policy))))
          
          ;; Deactivate policy
          (map-set policies policy-id
            (merge policy { active: false })
          )
          
          ;; Update holder stats
          (match (map-get? policy-holders (get policy-holder policy))
            holder-data
              (map-set policy-holders (get policy-holder policy)
                (merge holder-data { active-policies: (- (get active-policies holder-data) u1) })
              )
            true
          )
          
          (update-contract-balance refund-amount false)
          (ok refund-amount)
        )
      )
    err-invalid-policy
  )
)

;; Read-only Functions

(define-read-only (get-policy (policy-id uint))
  (map-get? policies policy-id)
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims claim-id)
)

(define-read-only (get-policy-holder-info (holder principal))
  (map-get? policy-holders holder)
)

(define-read-only (get-contract-stats)
  {
    total-policies: (var-get policy-counter),
    total-claims: (var-get claim-counter),
    total-premiums: (var-get total-premiums-collected),
    total-payouts: (var-get total-claims-paid),
    contract-balance: (var-get contract-balance)
  }
)

(define-read-only (is-policy-location-registered (location (string-ascii 50)) (policy-id uint))
  (default-to false (get exists (map-get? location-policies { location-id: location, policy-id: policy-id })))
)

(define-read-only (get-policy-counter)
  (var-get policy-counter)
)

(define-read-only (get-claim-counter)
  (var-get claim-counter)
)

;; Admin Functions

(define-public (set-contract-admin (new-admin principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) err-owner-only)
    (ok (var-set contract-admin new-admin))
  )
)

(define-public (emergency-withdraw (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) err-owner-only)
    (asserts! (<= amount (var-get contract-balance)) err-insufficient-funds)
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (update-contract-balance amount false)
    (ok amount)
  )
)


