;; Data Marketplace Contract
;; Enables individuals to sell anonymized data to researchers and companies

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-price (err u103))
(define-constant err-invalid-duration (err u104))
(define-constant err-listing-inactive (err u105))
(define-constant err-access-expired (err u106))
(define-constant err-already-rated (err u107))
(define-constant err-invalid-rating (err u108))

(define-constant platform-fee-percent u3) ;; 3% platform fee

;; Data Variables
(define-data-var listing-nonce uint u0)
(define-data-var access-token-nonce uint u0)
(define-data-var rating-nonce uint u0)

;; Data Maps
(define-map data-listings
  uint
  {
    owner: principal,
    category: (string-ascii 50),
    metadata-hash: (string-ascii 64),
    price: uint,
    access-duration: uint,
    is-active: bool,
    total-sales: uint,
    created-at: uint
  }
)

(define-map access-tokens
  uint
  {
    listing-id: uint,
    buyer: principal,
    purchased-at: uint,
    expires-at: uint,
    is-active: bool
  }
)

(define-map payments
  { listing-id: uint, buyer: principal }
  {
    amount: uint,
    timestamp: uint,
    token-id: uint
  }
)

(define-map ratings
  uint
  {
    listing-id: uint,
    rater: principal,
    score: uint,
    comment: (string-ascii 200),
    timestamp: uint
  }
)

(define-map listing-ratings
  uint
  {
    total-score: uint,
    rating-count: uint,
    average-score: uint
  }
)

(define-map user-ratings
  { listing-id: uint, user: principal }
  bool
)

(define-map usage-logs
  { token-id: uint, access-time: uint }
  {
    data-hash: (string-ascii 64),
    accessed: bool
  }
)

;; Read-only functions
(define-read-only (get-listing (listing-id uint))
  (map-get? data-listings listing-id)
)

(define-read-only (get-access-token (token-id uint))
  (map-get? access-tokens token-id)
)

(define-read-only (get-payment (listing-id uint) (buyer principal))
  (map-get? payments { listing-id: listing-id, buyer: buyer })
)

(define-read-only (get-rating (rating-id uint))
  (map-get? ratings rating-id)
)

(define-read-only (get-listing-rating-summary (listing-id uint))
  (map-get? listing-ratings listing-id)
)

(define-read-only (check-access (token-id uint))
  (match (map-get? access-tokens token-id)
    token
    (ok {
      is-active: (get is-active token),
      is-expired: (> block-height (get expires-at token)),
      buyer: (get buyer token),
      listing-id: (get listing-id token)
    })
    err-not-found
  )
)

(define-read-only (has-user-rated (listing-id uint) (user principal))
  (default-to false (map-get? user-ratings { listing-id: listing-id, user: user }))
)

;; Public functions

;; Create data listing
(define-public (create-listing 
    (category (string-ascii 50))
    (metadata-hash (string-ascii 64))
    (price uint)
    (access-duration uint))
  (let
    (
      (listing-id (+ (var-get listing-nonce) u1))
    )
    (asserts! (> price u0) err-invalid-price)
    (asserts! (> access-duration u0) err-invalid-duration)
    
    (map-set data-listings listing-id {
      owner: tx-sender,
      category: category,
      metadata-hash: metadata-hash,
      price: price,
      access-duration: access-duration,
      is-active: true,
      total-sales: u0,
      created-at: block-height
    })
    
    ;; Initialize rating summary
    (map-set listing-ratings listing-id {
      total-score: u0,
      rating-count: u0,
      average-score: u0
    })
    
    (var-set listing-nonce listing-id)
    (ok listing-id)
  )
)

;; Purchase data access
(define-public (purchase-access (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? data-listings listing-id) err-not-found))
      (token-id (+ (var-get access-token-nonce) u1))
      (price (get price listing))
      (platform-fee (/ (* price platform-fee-percent) u100))
      (owner-payment (- price platform-fee))
    )
    (asserts! (get is-active listing) err-listing-inactive)
    (asserts! (not (is-eq tx-sender (get owner listing))) err-unauthorized)
    
    ;; Transfer payment
    (try! (stx-transfer? price tx-sender (as-contract tx-sender)))
    
    ;; Pay data owner
    (try! (as-contract (stx-transfer? owner-payment tx-sender (get owner listing))))
    
    ;; Pay platform fee to contract owner
    (try! (as-contract (stx-transfer? platform-fee tx-sender contract-owner)))
    
    ;; Create access token
    (map-set access-tokens token-id {
      listing-id: listing-id,
      buyer: tx-sender,
      purchased-at: block-height,
      expires-at: (+ block-height (get access-duration listing)),
      is-active: true
    })
    
    ;; Record payment
    (map-set payments { listing-id: listing-id, buyer: tx-sender } {
      amount: price,
      timestamp: block-height,
      token-id: token-id
    })
    
    ;; Update listing sales
    (map-set data-listings listing-id
      (merge listing {
        total-sales: (+ (get total-sales listing) u1)
      })
    )
    
    (var-set access-token-nonce token-id)
    (ok token-id)
  )
)

;; Log data access
(define-public (log-access (token-id uint) (data-hash (string-ascii 64)))
  (let
    (
      (token (unwrap! (map-get? access-tokens token-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer token)) err-unauthorized)
    (asserts! (get is-active token) err-access-expired)
    (asserts! (<= block-height (get expires-at token)) err-access-expired)
    
    (ok (map-set usage-logs
      { token-id: token-id, access-time: block-height }
      {
        data-hash: data-hash,
        accessed: true
      }
    ))
  )
)

;; Rate data listing
(define-public (rate-listing (listing-id uint) (score uint) (comment (string-ascii 200)))
  (let
    (
      (listing (unwrap! (map-get? data-listings listing-id) err-not-found))
      (rating-id (+ (var-get rating-nonce) u1))
      (rating-summary (unwrap! (map-get? listing-ratings listing-id) err-not-found))
      (new-total-score (+ (get total-score rating-summary) score))
      (new-rating-count (+ (get rating-count rating-summary) u1))
      (new-average (/ new-total-score new-rating-count))
    )
    (asserts! (<= score u5) err-invalid-rating)
    (asserts! (>= score u1) err-invalid-rating)
    (asserts! (not (has-user-rated listing-id tx-sender)) err-already-rated)
    
    ;; Create rating
    (map-set ratings rating-id {
      listing-id: listing-id,
      rater: tx-sender,
      score: score,
      comment: comment,
      timestamp: block-height
    })
    
    ;; Update rating summary
    (map-set listing-ratings listing-id {
      total-score: new-total-score,
      rating-count: new-rating-count,
      average-score: new-average
    })
    
    ;; Mark user as rated
    (map-set user-ratings { listing-id: listing-id, user: tx-sender } true)
    
    (var-set rating-nonce rating-id)
    (ok rating-id)
  )
)

;; Update listing price
(define-public (update-listing-price (listing-id uint) (new-price uint))
  (let
    (
      (listing (unwrap! (map-get? data-listings listing-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner listing)) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-price)
    
    (ok (map-set data-listings listing-id
      (merge listing { price: new-price })
    ))
  )
)

;; Deactivate listing
(define-public (deactivate-listing (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? data-listings listing-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner listing)) err-unauthorized)
    
    (ok (map-set data-listings listing-id
      (merge listing { is-active: false })
    ))
  )
)

;; Revoke access token
(define-public (revoke-access (token-id uint))
  (let
    (
      (token (unwrap! (map-get? access-tokens token-id) err-not-found))
      (listing (unwrap! (map-get? data-listings (get listing-id token)) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner listing)) err-unauthorized)
    
    (ok (map-set access-tokens token-id
      (merge token { is-active: false })
    ))
  )
)

