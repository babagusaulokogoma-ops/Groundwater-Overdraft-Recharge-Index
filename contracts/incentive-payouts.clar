;; title: incentive-payouts
;; version: 1.0.0
;; summary: Pays per AF of net recharge reaching target thresholds
;; description: Distributes financial incentives to participants who achieve
;;              managed aquifer recharge targets, with tiered reward structures
;;              based on volume thresholds.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-unauthorized (err u301))
(define-constant err-invalid-amount (err u302))
(define-constant err-insufficient-funds (err u303))
(define-constant err-claim-not-found (err u304))
(define-constant err-already-claimed (err u305))
(define-constant err-below-threshold (err u306))
(define-constant err-invalid-tier (err u307))
(define-constant err-transfer-failed (err u308))

;; Reward tiers (in microSTX per AF)
(define-constant tier1-threshold u100)   ;; 100 AF minimum
(define-constant tier1-rate u1000000)    ;; 1 STX per AF
(define-constant tier2-threshold u500)   ;; 500 AF minimum
(define-constant tier2-rate u1500000)    ;; 1.5 STX per AF
(define-constant tier3-threshold u1000)  ;; 1000 AF minimum
(define-constant tier3-rate u2000000)    ;; 2 STX per AF

;; data vars
(define-data-var fund-manager principal tx-sender)
(define-data-var total-fund-balance uint u0)
(define-data-var total-payouts uint u0)
(define-data-var total-claims uint u0)
(define-data-var current-season uint u1)
(define-data-var min-recharge-threshold uint u50) ;; Minimum 50 AF to qualify

;; data maps
;; Track payout claims by participants
(define-map payout-claims
  { claim-id: uint }
  {
    participant: principal,
    net-recharge-af: uint,
    reward-amount: uint,
    tier: uint,
    season: uint,
    claimed-at: uint,
    is-paid: bool,
    verified: bool
  }
)

;; Track claims per participant
(define-map participant-claims
  { participant: principal }
  {
    total-claims: uint,
    total-earned: uint,
    last-claim-id: uint
  }
)

;; Season-based reward pools
(define-map season-pools
  { season: uint }
  {
    allocated-amount: uint,
    distributed-amount: uint,
    participant-count: uint,
    start-block: uint,
    end-block: uint,
    is-active: bool
  }
)

;; Track authorized verifiers
(define-map authorized-verifiers
  { verifier: principal }
  { authorized: bool }
)

;; Track payout history for auditing
(define-map payout-history
  { season: uint, participant: principal }
  {
    total-af-rewarded: uint,
    total-amount-paid: uint,
    claim-count: uint
  }
)

;; public functions

;; Fund the incentive pool
(define-public (fund-pool (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set total-fund-balance (+ (var-get total-fund-balance) amount))
    (ok true)
  )
)

;; Create a new payout claim
(define-public (create-claim (net-recharge-af uint))
  (let
    (
      (new-claim-id (+ (var-get total-claims) u1))
      (tier (calculate-tier net-recharge-af))
      (reward (calculate-reward net-recharge-af tier))
      (participant-data (default-to 
        { total-claims: u0, total-earned: u0, last-claim-id: u0 }
        (map-get? participant-claims { participant: tx-sender })))
    )
    (asserts! (>= net-recharge-af (var-get min-recharge-threshold)) err-below-threshold)
    (asserts! (> tier u0) err-invalid-tier)
    (asserts! (<= reward (var-get total-fund-balance)) err-insufficient-funds)
    
    ;; Create claim record
    (map-set payout-claims
      { claim-id: new-claim-id }
      {
        participant: tx-sender,
        net-recharge-af: net-recharge-af,
        reward-amount: reward,
        tier: tier,
        season: (var-get current-season),
        claimed-at: stacks-block-height,
        is-paid: false,
        verified: false
      }
    )
    
    ;; Update participant claims
    (map-set participant-claims
      { participant: tx-sender }
      {
        total-claims: (+ (get total-claims participant-data) u1),
        total-earned: (get total-earned participant-data),
        last-claim-id: new-claim-id
      }
    )
    
    (var-set total-claims new-claim-id)
    (ok new-claim-id)
  )
)

;; Verify and approve a claim
(define-public (verify-claim (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? payout-claims { claim-id: claim-id }) err-claim-not-found))
    )
    (asserts! (or (is-eq tx-sender (var-get fund-manager)) (is-verifier tx-sender)) err-unauthorized)
    (asserts! (not (get is-paid claim)) err-already-claimed)
    
    (map-set payout-claims
      { claim-id: claim-id }
      (merge claim { verified: true })
    )
    (ok true)
  )
)

;; Process payout for verified claim
(define-public (process-payout (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? payout-claims { claim-id: claim-id }) err-claim-not-found))
      (reward-amount (get reward-amount claim))
      (participant (get participant claim))
      (season (get season claim))
    )
    (asserts! (is-eq tx-sender (var-get fund-manager)) err-unauthorized)
    (asserts! (get verified claim) err-unauthorized)
    (asserts! (not (get is-paid claim)) err-already-claimed)
    (asserts! (<= reward-amount (var-get total-fund-balance)) err-insufficient-funds)
    
    ;; Transfer reward
    (try! (as-contract (stx-transfer? reward-amount tx-sender participant)))
    
    ;; Update claim status
    (map-set payout-claims
      { claim-id: claim-id }
      (merge claim { is-paid: true })
    )
    
    ;; Update balances
    (var-set total-fund-balance (- (var-get total-fund-balance) reward-amount))
    (var-set total-payouts (+ (var-get total-payouts) reward-amount))
    
    ;; Update participant earnings
    (let
      (
        (participant-data (unwrap! (map-get? participant-claims { participant: participant }) err-claim-not-found))
      )
      (map-set participant-claims
        { participant: participant }
        (merge participant-data {
          total-earned: (+ (get total-earned participant-data) reward-amount)
        })
      )
    )
    
    ;; Update payout history
    (update-payout-history season participant (get net-recharge-af claim) reward-amount)
    
    (ok true)
  )
)

;; Initialize a new season with allocated funds
(define-public (start-new-season (allocated-amount uint))
  (let
    (
      (season (var-get current-season))
    )
    (asserts! (is-eq tx-sender (var-get fund-manager)) err-unauthorized)
    (asserts! (<= allocated-amount (var-get total-fund-balance)) err-insufficient-funds)
    
    (map-set season-pools
      { season: season }
      {
        allocated-amount: allocated-amount,
        distributed-amount: u0,
        participant-count: u0,
        start-block: stacks-block-height,
        end-block: u0,
        is-active: true
      }
    )
    
    (var-set current-season (+ season u1))
    (ok season)
  )
)

;; Close current season
(define-public (close-season (season uint))
  (let
    (
      (season-data (unwrap! (map-get? season-pools { season: season }) err-invalid-tier))
    )
    (asserts! (is-eq tx-sender (var-get fund-manager)) err-unauthorized)
    
    (map-set season-pools
      { season: season }
      (merge season-data {
        end-block: stacks-block-height,
        is-active: false
      })
    )
    (ok true)
  )
)

;; Authorize a verifier
(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers
      { verifier: verifier }
      { authorized: true }
    )
    (ok true)
  )
)

;; Update fund manager
(define-public (set-fund-manager (new-manager principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set fund-manager new-manager)
    (ok true)
  )
)

;; Update minimum recharge threshold
(define-public (set-min-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender (var-get fund-manager)) err-unauthorized)
    (var-set min-recharge-threshold new-threshold)
    (ok true)
  )
)

;; read only functions

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (map-get? payout-claims { claim-id: claim-id })
)

;; Get participant claim summary
(define-read-only (get-participant-claims (participant principal))
  (map-get? participant-claims { participant: participant })
)

;; Get season pool information
(define-read-only (get-season-pool (season uint))
  (map-get? season-pools { season: season })
)

;; Get payout history
(define-read-only (get-payout-history (season uint) (participant principal))
  (map-get? payout-history { season: season, participant: participant })
)

;; Check if verifier is authorized
(define-read-only (is-verifier (verifier principal))
  (default-to false (get authorized (map-get? authorized-verifiers { verifier: verifier })))
)

;; Get fund balance
(define-read-only (get-fund-balance)
  (ok (var-get total-fund-balance))
)

;; Get total payouts
(define-read-only (get-total-payouts)
  (ok (var-get total-payouts))
)

;; Get current season
(define-read-only (get-current-season)
  (ok (var-get current-season))
)

;; Calculate potential reward
(define-read-only (calculate-potential-reward (net-recharge-af uint))
  (let
    (
      (tier (calculate-tier net-recharge-af))
    )
    (ok (calculate-reward net-recharge-af tier))
  )
)

;; private functions

;; Determine reward tier based on recharge volume
(define-private (calculate-tier (net-recharge-af uint))
  (if (>= net-recharge-af tier3-threshold)
    u3
    (if (>= net-recharge-af tier2-threshold)
      u2
      (if (>= net-recharge-af tier1-threshold)
        u1
        u0
      )
    )
  )
)

;; Calculate reward amount based on tier
(define-private (calculate-reward (net-recharge-af uint) (tier uint))
  (if (is-eq tier u3)
    (* net-recharge-af tier3-rate)
    (if (is-eq tier u2)
      (* net-recharge-af tier2-rate)
      (if (is-eq tier u1)
        (* net-recharge-af tier1-rate)
        u0
      )
    )
  )
)

;; Update payout history
(define-private (update-payout-history (season uint) (participant principal) (af-rewarded uint) (amount-paid uint))
  (let
    (
      (history (default-to
        { total-af-rewarded: u0, total-amount-paid: u0, claim-count: u0 }
        (map-get? payout-history { season: season, participant: participant })))
    )
    (map-set payout-history
      { season: season, participant: participant }
      {
        total-af-rewarded: (+ (get total-af-rewarded history) af-rewarded),
        total-amount-paid: (+ (get total-amount-paid history) amount-paid),
        claim-count: (+ (get claim-count history) u1)
      }
    )
    true
  )
)

