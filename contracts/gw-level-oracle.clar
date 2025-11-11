;; title: gw-level-oracle
;; version: 1.0.0
;; summary: Piezometer network depth-to-water aggregation oracle
;; description: Manages groundwater level measurements from distributed piezometer networks,
;;              providing reliable depth-to-water data for recharge monitoring systems.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-reading (err u102))
(define-constant err-well-not-found (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-depth (err u105))

;; Maximum depth in feet (reasonable limit for piezometers)
(define-constant max-depth u10000)

;; data vars
(define-data-var oracle-operator principal tx-sender)
(define-data-var total-wells uint u0)
(define-data-var last-update-block uint u0)
(define-data-var network-average-depth uint u0)

;; data maps
;; Store piezometer well information
(define-map wells
  { well-id: uint }
  {
    location: (string-ascii 100),
    depth-to-water: uint,
    last-reading-block: uint,
    total-readings: uint,
    is-active: bool,
    registered-at: uint
  }
)

;; Store historical readings for trend analysis
(define-map reading-history
  { well-id: uint, reading-index: uint }
  {
    depth-to-water: uint,
    block-height: uint,
    timestamp: uint
  }
)

;; Track authorized data submitters
(define-map authorized-submitters
  { submitter: principal }
  { authorized: bool }
)

;; public functions

;; Register a new piezometer well
(define-public (register-well (location (string-ascii 100)))
  (let
    (
      (new-well-id (+ (var-get total-wells) u1))
    )
    (asserts! (is-eq tx-sender (var-get oracle-operator)) err-unauthorized)
    (asserts! (is-none (map-get? wells { well-id: new-well-id })) err-already-exists)
    
    (map-set wells
      { well-id: new-well-id }
      {
        location: location,
        depth-to-water: u0,
        last-reading-block: stacks-block-height,
        total-readings: u0,
        is-active: true,
        registered-at: stacks-block-height
      }
    )
    (var-set total-wells new-well-id)
    (ok new-well-id)
  )
)

;; Record a new depth-to-water reading
(define-public (record-reading (well-id uint) (depth-to-water uint))
  (let
    (
      (well (unwrap! (map-get? wells { well-id: well-id }) err-well-not-found))
      (reading-count (get total-readings well))
    )
    (asserts! (or (is-eq tx-sender (var-get oracle-operator)) (is-authorized tx-sender)) err-unauthorized)
    (asserts! (> depth-to-water u0) err-invalid-depth)
    (asserts! (<= depth-to-water max-depth) err-invalid-reading)
    (asserts! (get is-active well) err-invalid-reading)
    
    ;; Update well data
    (map-set wells
      { well-id: well-id }
      (merge well {
        depth-to-water: depth-to-water,
        last-reading-block: stacks-block-height,
        total-readings: (+ reading-count u1)
      })
    )
    
    ;; Store historical reading
    (map-set reading-history
      { well-id: well-id, reading-index: (+ reading-count u1) }
      {
        depth-to-water: depth-to-water,
        block-height: stacks-block-height,
        timestamp: u0
      }
    )
    
    ;; Update network average
    (var-set last-update-block stacks-block-height)
    (ok true)
  )
)

;; Deactivate a well (maintenance, decommissioning)
(define-public (deactivate-well (well-id uint))
  (let
    (
      (well (unwrap! (map-get? wells { well-id: well-id }) err-well-not-found))
    )
    (asserts! (is-eq tx-sender (var-get oracle-operator)) err-unauthorized)
    (map-set wells
      { well-id: well-id }
      (merge well { is-active: false })
    )
    (ok true)
  )
)

;; Reactivate a well
(define-public (reactivate-well (well-id uint))
  (let
    (
      (well (unwrap! (map-get? wells { well-id: well-id }) err-well-not-found))
    )
    (asserts! (is-eq tx-sender (var-get oracle-operator)) err-unauthorized)
    (map-set wells
      { well-id: well-id }
      (merge well { is-active: true })
    )
    (ok true)
  )
)

;; Authorize a data submitter
(define-public (authorize-submitter (submitter principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-submitters
      { submitter: submitter }
      { authorized: true }
    )
    (ok true)
  )
)

;; Revoke submitter authorization
(define-public (revoke-submitter (submitter principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-submitters
      { submitter: submitter }
      { authorized: false }
    )
    (ok true)
  )
)

;; Update oracle operator
(define-public (set-oracle-operator (new-operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set oracle-operator new-operator)
    (ok true)
  )
)

;; Calculate and update network average depth
(define-public (update-network-average (well-ids (list 100 uint)))
  (let
    (
      (total-depth (fold sum-well-depths well-ids u0))
      (active-wells (len well-ids))
      (average (if (> active-wells u0) (/ total-depth active-wells) u0))
    )
    (asserts! (is-eq tx-sender (var-get oracle-operator)) err-unauthorized)
    (var-set network-average-depth average)
    (ok average)
  )
)

;; read only functions

;; Get well information
(define-read-only (get-well (well-id uint))
  (map-get? wells { well-id: well-id })
)

;; Get historical reading
(define-read-only (get-reading (well-id uint) (reading-index uint))
  (map-get? reading-history { well-id: well-id, reading-index: reading-index })
)

;; Check if submitter is authorized
(define-read-only (is-authorized (submitter principal))
  (default-to false (get authorized (map-get? authorized-submitters { submitter: submitter })))
)

;; Get total number of wells
(define-read-only (get-total-wells)
  (ok (var-get total-wells))
)

;; Get network average depth
(define-read-only (get-network-average)
  (ok (var-get network-average-depth))
)

;; Get last update block
(define-read-only (get-last-update-block)
  (ok (var-get last-update-block))
)

;; Get oracle operator
(define-read-only (get-oracle-operator)
  (ok (var-get oracle-operator))
)

;; private functions

;; Helper function to sum well depths for average calculation
(define-private (sum-well-depths (well-id uint) (accumulator uint))
  (let
    (
      (well (map-get? wells { well-id: well-id }))
    )
    (match well
      well-data
        (if (get is-active well-data)
          (+ accumulator (get depth-to-water well-data))
          accumulator
        )
      accumulator
    )
  )
)

