;; title: recharge-accounting
;; version: 1.0.0
;; summary: Credits infiltration volumes vs baseline extraction
;; description: Tracks managed aquifer recharge (MAR) activities and maintains
;;              a transparent accounting system comparing recharge volumes against
;;              baseline groundwater extraction rates.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-unauthorized (err u201))
(define-constant err-invalid-volume (err u202))
(define-constant err-invalid-location (err u203))
(define-constant err-participant-not-found (err u204))
(define-constant err-already-registered (err u205))
(define-constant err-invalid-period (err u206))
(define-constant err-negative-balance (err u207))

;; Conversion factor: 1 acre-foot = 325,851 gallons
(define-constant gallons-per-af u325851)

;; data vars
(define-data-var accounting-manager principal tx-sender)
(define-data-var total-participants uint u0)
(define-data-var total-recharge-volume uint u0)
(define-data-var total-extraction-volume uint u0)
(define-data-var baseline-period-blocks uint u52560) ;; Approx 1 year in blocks
(define-data-var current-period uint u1)

;; data maps
;; Register participants in the recharge program
(define-map participants
  { participant-id: uint }
  {
    owner: principal,
    name: (string-ascii 100),
    location: (string-ascii 100),
    registered-at: uint,
    is-active: bool,
    total-recharge: uint,
    total-extraction: uint
  }
)

;; Track individual recharge events
(define-map recharge-events
  { participant-id: uint, event-id: uint }
  {
    volume-af: uint,
    location: (string-ascii 100),
    method: (string-ascii 50),
    block-height: uint,
    timestamp: uint,
    verified: bool
  }
)

;; Track extraction/pumping events
(define-map extraction-events
  { participant-id: uint, event-id: uint }
  {
    volume-af: uint,
    purpose: (string-ascii 50),
    block-height: uint,
    timestamp: uint
  }
)

;; Track event counts per participant
(define-map participant-event-counts
  { participant-id: uint }
  {
    recharge-count: uint,
    extraction-count: uint
  }
)

;; Period-based accounting summaries
(define-map period-summary
  { period: uint }
  {
    total-recharge: uint,
    total-extraction: uint,
    net-recharge: uint,
    participant-count: uint,
    start-block: uint,
    end-block: uint
  }
)

;; Baseline extraction rates by participant
(define-map baseline-extraction
  { participant-id: uint }
  { baseline-af: uint }
)

;; public functions

;; Register a new participant
(define-public (register-participant (name (string-ascii 100)) (location (string-ascii 100)))
  (let
    (
      (new-participant-id (+ (var-get total-participants) u1))
    )
    (asserts! (is-none (map-get? participants { participant-id: new-participant-id })) err-already-registered)
    
    (map-set participants
      { participant-id: new-participant-id }
      {
        owner: tx-sender,
        name: name,
        location: location,
        registered-at: stacks-block-height,
        is-active: true,
        total-recharge: u0,
        total-extraction: u0
      }
    )
    
    (map-set participant-event-counts
      { participant-id: new-participant-id }
      {
        recharge-count: u0,
        extraction-count: u0
      }
    )
    
    (var-set total-participants new-participant-id)
    (ok new-participant-id)
  )
)

;; Log a managed aquifer recharge event
(define-public (log-recharge (participant-id uint) (volume-af uint) (location (string-ascii 100)) (method (string-ascii 50)))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (event-counts (unwrap! (map-get? participant-event-counts { participant-id: participant-id }) err-participant-not-found))
      (new-event-id (+ (get recharge-count event-counts) u1))
    )
    (asserts! (or (is-eq tx-sender (var-get accounting-manager)) (is-eq tx-sender (get owner participant))) err-unauthorized)
    (asserts! (> volume-af u0) err-invalid-volume)
    (asserts! (get is-active participant) err-unauthorized)
    
    ;; Record recharge event
    (map-set recharge-events
      { participant-id: participant-id, event-id: new-event-id }
      {
        volume-af: volume-af,
        location: location,
        method: method,
        block-height: stacks-block-height,
        timestamp: u0,
        verified: false
      }
    )
    
    ;; Update participant totals
    (map-set participants
      { participant-id: participant-id }
      (merge participant {
        total-recharge: (+ (get total-recharge participant) volume-af)
      })
    )
    
    ;; Update event counts
    (map-set participant-event-counts
      { participant-id: participant-id }
      (merge event-counts {
        recharge-count: new-event-id
      })
    )
    
    ;; Update global totals
    (var-set total-recharge-volume (+ (var-get total-recharge-volume) volume-af))
    (ok new-event-id)
  )
)

;; Log an extraction/pumping event
(define-public (log-extraction (participant-id uint) (volume-af uint) (purpose (string-ascii 50)))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (event-counts (unwrap! (map-get? participant-event-counts { participant-id: participant-id }) err-participant-not-found))
      (new-event-id (+ (get extraction-count event-counts) u1))
    )
    (asserts! (or (is-eq tx-sender (var-get accounting-manager)) (is-eq tx-sender (get owner participant))) err-unauthorized)
    (asserts! (> volume-af u0) err-invalid-volume)
    (asserts! (get is-active participant) err-unauthorized)
    
    ;; Record extraction event
    (map-set extraction-events
      { participant-id: participant-id, event-id: new-event-id }
      {
        volume-af: volume-af,
        purpose: purpose,
        block-height: stacks-block-height,
        timestamp: u0
      }
    )
    
    ;; Update participant totals
    (map-set participants
      { participant-id: participant-id }
      (merge participant {
        total-extraction: (+ (get total-extraction participant) volume-af)
      })
    )
    
    ;; Update event counts
    (map-set participant-event-counts
      { participant-id: participant-id }
      (merge event-counts {
        extraction-count: new-event-id
      })
    )
    
    ;; Update global totals
    (var-set total-extraction-volume (+ (var-get total-extraction-volume) volume-af))
    (ok new-event-id)
  )
)

;; Set baseline extraction for a participant
(define-public (set-baseline (participant-id uint) (baseline-af uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
    )
    (asserts! (is-eq tx-sender (var-get accounting-manager)) err-unauthorized)
    (map-set baseline-extraction
      { participant-id: participant-id }
      { baseline-af: baseline-af }
    )
    (ok true)
  )
)

;; Verify a recharge event
(define-public (verify-recharge-event (participant-id uint) (event-id uint))
  (let
    (
      (event (unwrap! (map-get? recharge-events { participant-id: participant-id, event-id: event-id }) err-invalid-location))
    )
    (asserts! (is-eq tx-sender (var-get accounting-manager)) err-unauthorized)
    (map-set recharge-events
      { participant-id: participant-id, event-id: event-id }
      (merge event { verified: true })
    )
    (ok true)
  )
)

;; Close current period and create summary
(define-public (close-period)
  (let
    (
      (period (var-get current-period))
      (total-recharge (var-get total-recharge-volume))
      (total-extraction (var-get total-extraction-volume))
      (net-recharge (if (>= total-recharge total-extraction) 
                      (- total-recharge total-extraction) 
                      u0))
    )
    (asserts! (is-eq tx-sender (var-get accounting-manager)) err-unauthorized)
    
    (map-set period-summary
      { period: period }
      {
        total-recharge: total-recharge,
        total-extraction: total-extraction,
        net-recharge: net-recharge,
        participant-count: (var-get total-participants),
        start-block: u0,
        end-block: stacks-block-height
      }
    )
    
    (var-set current-period (+ period u1))
    (ok period)
  )
)

;; Update accounting manager
(define-public (set-accounting-manager (new-manager principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set accounting-manager new-manager)
    (ok true)
  )
)

;; read only functions

;; Get participant information
(define-read-only (get-participant (participant-id uint))
  (map-get? participants { participant-id: participant-id })
)

;; Get recharge event details
(define-read-only (get-recharge-event (participant-id uint) (event-id uint))
  (map-get? recharge-events { participant-id: participant-id, event-id: event-id })
)

;; Get extraction event details
(define-read-only (get-extraction-event (participant-id uint) (event-id uint))
  (map-get? extraction-events { participant-id: participant-id, event-id: event-id })
)

;; Calculate net recharge for a participant
(define-read-only (get-net-recharge (participant-id uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (total-recharge (get total-recharge participant))
      (total-extraction (get total-extraction participant))
    )
    (ok (if (>= total-recharge total-extraction) 
          (- total-recharge total-extraction) 
          u0))
  )
)

;; Get baseline extraction
(define-read-only (get-baseline (participant-id uint))
  (map-get? baseline-extraction { participant-id: participant-id })
)

;; Get period summary
(define-read-only (get-period-summary (period uint))
  (map-get? period-summary { period: period })
)

;; Get total participants
(define-read-only (get-total-participants)
  (ok (var-get total-participants))
)

;; Get global totals
(define-read-only (get-global-totals)
  (ok {
    total-recharge: (var-get total-recharge-volume),
    total-extraction: (var-get total-extraction-volume),
    net-recharge: (if (>= (var-get total-recharge-volume) (var-get total-extraction-volume))
                    (- (var-get total-recharge-volume) (var-get total-extraction-volume))
                    u0)
  })
)

;; Get current period
(define-read-only (get-current-period)
  (ok (var-get current-period))
)

;; private functions
;; (none required for this contract)

