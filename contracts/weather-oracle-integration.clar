;; Weather Oracle Integration Contract
;; Manages weather data submission, validation, and threshold monitoring for agricultural insurance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-data (err u102))
(define-constant err-location-not-found (err u103))
(define-constant err-duplicate-submission (err u104))
(define-constant err-threshold-exceeded (err u105))

;; Drought threshold: less than 25mm rainfall in 30 days
(define-constant drought-threshold u25)
;; Flood threshold: more than 300mm rainfall in 7 days
(define-constant flood-threshold u300)

;; Data Variables
(define-data-var oracle-admin principal tx-sender)
(define-data-var minimum-data-sources uint u3)
(define-data-var data-submission-count uint u0)

;; Data Maps
;; Store weather data by location and timestamp
(define-map weather-data
  { location-id: (string-ascii 50), timestamp: uint }
  {
    rainfall-mm: uint,
    temperature-celsius: int,
    humidity-percent: uint,
    data-source: principal,
    verified: bool,
    submission-block: uint
  }
)

;; Track authorized data sources and their reputation scores
(define-map data-sources
  principal
  {
    authorized: bool,
    reputation-score: uint,
    total-submissions: uint,
    verified-submissions: uint,
    registration-block: uint
  }
)

;; Store location-specific rainfall accumulation for monitoring
(define-map location-rainfall-tracker
  { location-id: (string-ascii 50), period-start: uint }
  {
    total-rainfall: uint,
    period-days: uint,
    last-updated: uint,
    event-triggered: bool
  }
)

;; Track triggered weather events for claim processing
(define-map weather-events
  uint
  {
    location-id: (string-ascii 50),
    event-type: (string-ascii 20),
    trigger-value: uint,
    trigger-timestamp: uint,
    verified: bool
  }
)

(define-data-var event-counter uint u0)

;; Private Functions

(define-private (is-authorized-source (source principal))
  (match (map-get? data-sources source)
    source-data (get authorized source-data)
    false
  )
)

(define-private (calculate-reputation-score (verified uint) (total uint))
  (if (is-eq total u0)
    u100
    (/ (* verified u100) total)
  )
)

(define-private (check-drought-condition (location (string-ascii 50)) (period-start uint) (total-rainfall uint))
  (if (< total-rainfall drought-threshold)
    (trigger-weather-event location "drought" total-rainfall period-start)
    (ok u0)
  )
)

(define-private (check-flood-condition (location (string-ascii 50)) (period-start uint) (total-rainfall uint))
  (if (> total-rainfall flood-threshold)
    (trigger-weather-event location "flood" total-rainfall period-start)
    (ok u0)
  )
)

(define-private (trigger-weather-event (location (string-ascii 50)) (event-type (string-ascii 20)) (value uint) (timestamp uint))
  (let
    (
      (event-id (+ (var-get event-counter) u1))
    )
    (map-set weather-events event-id
      {
        location-id: location,
        event-type: event-type,
        trigger-value: value,
        trigger-timestamp: timestamp,
        verified: true
      }
    )
    (var-set event-counter event-id)
    (ok event-id)
  )
)

;; Public Functions

;; Register a new data source
(define-public (register-data-source (source principal))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-admin)) err-owner-only)
    (ok (map-set data-sources source
      {
        authorized: true,
        reputation-score: u100,
        total-submissions: u0,
        verified-submissions: u0,
        registration-block: burn-block-height
      }
    ))
  )
)

;; Submit weather data (only authorized sources)
(define-public (submit-weather-data 
  (location (string-ascii 50))
  (timestamp uint)
  (rainfall uint)
  (temperature int)
  (humidity uint)
)
  (let
    (
      (source tx-sender)
    )
    (asserts! (is-authorized-source source) err-unauthorized)
    (asserts! (and (>= humidity u0) (<= humidity u100)) err-invalid-data)
    (asserts! (and (>= temperature -50) (<= temperature 60)) err-invalid-data)
    
    ;; Store weather data
    (map-set weather-data
      { location-id: location, timestamp: timestamp }
      {
        rainfall-mm: rainfall,
        temperature-celsius: temperature,
        humidity-percent: humidity,
        data-source: source,
        verified: false,
        submission-block: burn-block-height
      }
    )
    
    ;; Update data source statistics
    (match (map-get? data-sources source)
      source-data
        (map-set data-sources source
          (merge source-data { total-submissions: (+ (get total-submissions source-data) u1) })
        )
      false
    )
    
    ;; Update rainfall tracker
    (update-rainfall-tracker location timestamp rainfall)
  )
)

;; Update rainfall accumulation and check thresholds
(define-public (update-rainfall-tracker (location (string-ascii 50)) (timestamp uint) (rainfall uint))
  (let
    (
      (tracker-key { location-id: location, period-start: timestamp })
      (existing-tracker (map-get? location-rainfall-tracker tracker-key))
    )
    (match existing-tracker
      tracker
        (let
          (
            (new-total (+ (get total-rainfall tracker) rainfall))
          )
          (map-set location-rainfall-tracker tracker-key
            (merge tracker { total-rainfall: new-total, last-updated: timestamp })
          )
          ;; Check thresholds after update
          (begin
            (unwrap! (check-drought-condition location timestamp new-total) (ok false))
            (unwrap! (check-flood-condition location timestamp new-total) (ok false))
            (ok true)
          )
        )
      ;; Initialize new tracker
      (begin
        (map-set location-rainfall-tracker tracker-key
          {
            total-rainfall: rainfall,
            period-days: u1,
            last-updated: timestamp,
            event-triggered: false
          }
        )
        (ok true)
      )
    )
  )
)

;; Verify submitted weather data
(define-public (verify-weather-data (location (string-ascii 50)) (timestamp uint))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-admin)) err-owner-only)
    (match (map-get? weather-data { location-id: location, timestamp: timestamp })
      data
        (let
          (
            (source (get data-source data))
          )
          (map-set weather-data
            { location-id: location, timestamp: timestamp }
            (merge data { verified: true })
          )
          ;; Update source reputation
          (match (map-get? data-sources source)
            source-data
              (let
                (
                  (new-verified (+ (get verified-submissions source-data) u1))
                  (total (get total-submissions source-data))
                )
                (ok (map-set data-sources source
                  (merge source-data 
                    {
                      verified-submissions: new-verified,
                      reputation-score: (calculate-reputation-score new-verified total)
                    }
                  )
                ))
              )
            err-unauthorized
          )
        )
      err-location-not-found
    )
  )
)

;; Read-only Functions

(define-read-only (get-weather-data (location (string-ascii 50)) (timestamp uint))
  (map-get? weather-data { location-id: location, timestamp: timestamp })
)

(define-read-only (get-data-source-info (source principal))
  (map-get? data-sources source)
)

(define-read-only (get-rainfall-tracker (location (string-ascii 50)) (period-start uint))
  (map-get? location-rainfall-tracker { location-id: location, period-start: period-start })
)

(define-read-only (get-weather-event (event-id uint))
  (map-get? weather-events event-id)
)

(define-read-only (get-event-counter)
  (var-get event-counter)
)

(define-read-only (is-data-source-authorized (source principal))
  (is-authorized-source source)
)

(define-read-only (get-oracle-admin)
  (var-get oracle-admin)
)

;; Admin Functions

(define-public (set-oracle-admin (new-admin principal))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-admin)) err-owner-only)
    (ok (var-set oracle-admin new-admin))
  )
)

(define-public (revoke-data-source (source principal))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-admin)) err-owner-only)
    (match (map-get? data-sources source)
      source-data
        (ok (map-set data-sources source
          (merge source-data { authorized: false })
        ))
      err-unauthorized
    )
  )
)


