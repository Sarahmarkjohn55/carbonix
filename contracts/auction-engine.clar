;; title: Carbon Auction Engine
;; version: 1.0.0
;; summary: Carbon credit auction and bidding system
;; description: Handles creation of auctions, bid management, and settlement of carbon credit trades

;; No traits or cross-contract calls per requirements

;; ----------------------------
;; Constants
;; ----------------------------
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-AUCTION-NOT-FOUND (err u201))
(define-constant ERR-AUCTION-CLOSED (err u202))
(define-constant ERR-AUCTION-ACTIVE (err u203))
(define-constant ERR-BID-TOO-LOW (err u204))
(define-constant ERR-INSUFFICIENT-FUNDS (err u205))
(define-constant ERR-ALREADY-SETTLED (err u206))
(define-constant ERR-BID-NOT-FOUND (err u207))
(define-constant ERR-INVALID-DURATION (err u208))
(define-constant ERR-INVALID-AMOUNT (err u209))
(define-constant ERR-SELF-BID (err u210))
(define-constant ERR-AUCTION-NOT-ENDED (err u211))
(define-constant ERR-NO-BIDS (err u212))

(define-constant MIN-AUCTION-DURATION u144) ;; ~24 hours in blocks
(define-constant MAX-AUCTION-DURATION u4320) ;; ~30 days in blocks
(define-constant MIN-BID-AMOUNT u100) ;; Minimum bid in microSTX
(define-constant AUCTION-FEE-RATE u250) ;; 2.5% fee in basis points
(define-constant BASIS-POINTS u10000)

;; Auction states
(define-constant AUCTION-ACTIVE u1)
(define-constant AUCTION-ENDED u2)
(define-constant AUCTION-SETTLED u3)
(define-constant AUCTION-CANCELLED u4)

;; ----------------------------
;; Data Variables
;; ----------------------------
(define-data-var next-auction-id uint u1)
(define-data-var next-bid-id uint u1)
(define-data-var total-auctions uint u0)
(define-data-var total-bids uint u0)
(define-data-var total-volume uint u0)
(define-data-var platform-fees uint u0)

;; ----------------------------
;; Data Maps
;; ----------------------------
;; Carbon credit auctions
(define-map auctions
  { auction-id: uint }
  {
    seller: principal,
    project-id: uint,
    credit-quantity: uint,
    reserve-price: uint,
    current-highest-bid: uint,
    highest-bidder: (optional principal),
    start-block: uint,
    end-block: uint,
    status: uint,
    total-bids: uint,
    settled: bool,
    created-at: uint
  })

;; Bid tracking
(define-map bids
  { bid-id: uint }
  {
    auction-id: uint,
    bidder: principal,
    amount: uint,
    timestamp: uint,
    active: bool,
    refunded: bool
  })

;; Bidder balances for escrow
(define-map bidder-escrow
  { bidder: principal, auction-id: uint }
  { amount: uint })

;; Auction results and settlements
(define-map auction-results
  { auction-id: uint }
  {
    winning-bid: uint,
    winning-bidder: principal,
    final-price: uint,
    credits-transferred: uint,
    fees-collected: uint,
    settled-at: uint
  })

;; Platform statistics
(define-map auction-stats
  { period: uint }
  {
    auctions-count: uint,
    total-volume: uint,
    average-price: uint,
    highest-sale: uint
  })

;; ----------------------------
;; Private Helper Functions
;; ----------------------------
(define-private (auction-exists (auction-id uint))
  (is-some (map-get? auctions { auction-id: auction-id })))

(define-private (is-auction-active (auction-id uint))
  (match (map-get? auctions { auction-id: auction-id })
    auction (and (is-eq (get status auction) AUCTION-ACTIVE)
                 (< stacks-block-height (get end-block auction)))
    false))

(define-private (is-auction-ended (auction-id uint))
  (match (map-get? auctions { auction-id: auction-id })
    auction (>= stacks-block-height (get end-block auction))
    false))

(define-private (calculate-fee (amount uint))
  (/ (* amount AUCTION-FEE-RATE) BASIS-POINTS))

(define-private (validate-bid-amount (auction-id uint) (bid-amount uint))
  (match (map-get? auctions { auction-id: auction-id })
    auction (and (>= bid-amount MIN-BID-AMOUNT)
                 (>= bid-amount (get reserve-price auction))
                 (> bid-amount (get current-highest-bid auction)))
    false))

;; ----------------------------
;; Auction Management Functions
;; ----------------------------
(define-public (create-auction 
  (project-id uint)
  (credit-quantity uint)
  (reserve-price uint)
  (duration uint))
  (let ((auction-id (var-get next-auction-id))
        (end-block (+ stacks-block-height duration)))
    (begin
      (asserts! (> credit-quantity u0) ERR-INVALID-AMOUNT)
      (asserts! (>= reserve-price MIN-BID-AMOUNT) ERR-INVALID-AMOUNT)
      (asserts! (and (>= duration MIN-AUCTION-DURATION) 
                     (<= duration MAX-AUCTION-DURATION)) ERR-INVALID-DURATION)
      
      (map-set auctions { auction-id: auction-id }
        { seller: tx-sender,
          project-id: project-id,
          credit-quantity: credit-quantity,
          reserve-price: reserve-price,
          current-highest-bid: u0,
          highest-bidder: none,
          start-block: stacks-block-height,
          end-block: end-block,
          status: AUCTION-ACTIVE,
          total-bids: u0,
          settled: false,
          created-at: stacks-block-height })
      
      (var-set next-auction-id (+ auction-id u1))
      (var-set total-auctions (+ (var-get total-auctions) u1))
      (ok auction-id))))

(define-public (cancel-auction (auction-id uint))
  (let ((auction (unwrap! (map-get? auctions { auction-id: auction-id }) ERR-AUCTION-NOT-FOUND)))
    (begin
      (asserts! (is-eq tx-sender (get seller auction)) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get status auction) AUCTION-ACTIVE) ERR-AUCTION-CLOSED)
      (asserts! (is-eq (get total-bids auction) u0) ERR-AUCTION-ACTIVE)
      
      (map-set auctions { auction-id: auction-id }
        (merge auction { status: AUCTION-CANCELLED }))
      (ok true))))

;; ----------------------------
;; Bidding Functions
;; ----------------------------
(define-public (place-bid (auction-id uint) (bid-amount uint))
  (let ((auction (unwrap! (map-get? auctions { auction-id: auction-id }) ERR-AUCTION-NOT-FOUND))
        (bid-id (var-get next-bid-id)))
    (begin
      (asserts! (is-auction-active auction-id) ERR-AUCTION-CLOSED)
      (asserts! (not (is-eq tx-sender (get seller auction))) ERR-SELF-BID)
      (asserts! (validate-bid-amount auction-id bid-amount) ERR-BID-TOO-LOW)
      
      ;; Transfer bid amount to contract for escrow
      (try! (stx-transfer? bid-amount tx-sender (as-contract tx-sender)))
      
      ;; Record the bid
      (map-set bids { bid-id: bid-id }
        { auction-id: auction-id,
          bidder: tx-sender,
          amount: bid-amount,
          timestamp: stacks-block-height,
          active: true,
          refunded: false })
      
      ;; Update escrow balance
      (map-set bidder-escrow { bidder: tx-sender, auction-id: auction-id }
        { amount: bid-amount })
      
      ;; Refund previous highest bidder if exists
      (match (get highest-bidder auction)
        previous-bidder 
          (let ((previous-bid (get current-highest-bid auction)))
            (if (> previous-bid u0)
              (begin
                (try! (as-contract (stx-transfer? previous-bid (as-contract tx-sender) previous-bidder)))
                (map-delete bidder-escrow { bidder: previous-bidder, auction-id: auction-id }))
              true))
        true)
      
      ;; Update auction with new highest bid
      (map-set auctions { auction-id: auction-id }
        (merge auction { 
          current-highest-bid: bid-amount,
          highest-bidder: (some tx-sender),
          total-bids: (+ (get total-bids auction) u1) }))
      
      (var-set next-bid-id (+ bid-id u1))
      (var-set total-bids (+ (var-get total-bids) u1))
      (ok bid-id))))

;; ----------------------------
;; Settlement Functions
;; ----------------------------
(define-public (settle-auction (auction-id uint))
  (let ((auction (unwrap! (map-get? auctions { auction-id: auction-id }) ERR-AUCTION-NOT-FOUND)))
    (begin
      (asserts! (is-auction-ended auction-id) ERR-AUCTION-NOT-ENDED)
      (asserts! (not (get settled auction)) ERR-ALREADY-SETTLED)
      
      (match (get highest-bidder auction)
        winning-bidder
          (let ((winning-bid (get current-highest-bid auction))
                (fees (calculate-fee winning-bid))
                (seller-payment (- winning-bid fees)))
            (begin
              ;; Transfer payment to seller (minus fees)
              (try! (as-contract (stx-transfer? seller-payment (as-contract tx-sender) (get seller auction))))
              
              ;; Record fees
              (var-set platform-fees (+ (var-get platform-fees) fees))
              
              ;; Update auction status
              (map-set auctions { auction-id: auction-id }
                (merge auction { status: AUCTION-SETTLED, settled: true }))
              
              ;; Record settlement results
              (map-set auction-results { auction-id: auction-id }
                { winning-bid: winning-bid,
                  winning-bidder: winning-bidder,
                  final-price: winning-bid,
                  credits-transferred: (get credit-quantity auction),
                  fees-collected: fees,
                  settled-at: stacks-block-height })
              
              ;; Update total volume
              (var-set total-volume (+ (var-get total-volume) winning-bid))
              
              ;; Clear escrow
              (map-delete bidder-escrow { bidder: winning-bidder, auction-id: auction-id })
              
              (ok { winning-bidder: winning-bidder, final-price: winning-bid })))
        ;; No bids case
        (begin
          (map-set auctions { auction-id: auction-id }
            (merge auction { status: AUCTION-ENDED }))
          (ok { winning-bidder: tx-sender, final-price: u0 }))))))

(define-public (withdraw-bid (auction-id uint))
  (let ((auction (unwrap! (map-get? auctions { auction-id: auction-id }) ERR-AUCTION-NOT-FOUND))
        (escrow-amount (get amount (unwrap! (map-get? bidder-escrow { bidder: tx-sender, auction-id: auction-id }) ERR-BID-NOT-FOUND))))
    (begin
      (asserts! (is-eq (get status auction) AUCTION-CANCELLED) ERR-AUCTION-ACTIVE)
      
      ;; Refund the bid
      (try! (as-contract (stx-transfer? escrow-amount (as-contract tx-sender) tx-sender)))
      
      ;; Clear escrow
      (map-delete bidder-escrow { bidder: tx-sender, auction-id: auction-id })
      (ok escrow-amount))))

;; ----------------------------
;; Read-Only Functions
;; ----------------------------
(define-read-only (get-auction (auction-id uint))
  (map-get? auctions { auction-id: auction-id }))

(define-read-only (get-bid (bid-id uint))
  (map-get? bids { bid-id: bid-id }))

(define-read-only (get-auction-result (auction-id uint))
  (map-get? auction-results { auction-id: auction-id }))

(define-read-only (get-bidder-escrow (bidder principal) (auction-id uint))
  (map-get? bidder-escrow { bidder: bidder, auction-id: auction-id }))

(define-read-only (get-auction-stats)
  (ok {
    total-auctions: (var-get total-auctions),
    total-bids: (var-get total-bids),
    total-volume: (var-get total-volume),
    platform-fees: (var-get platform-fees),
    next-auction-id: (var-get next-auction-id)
  }))

(define-read-only (is-auction-winner (auction-id uint) (bidder principal))
  (match (map-get? auction-results { auction-id: auction-id })
    result (is-eq (get winning-bidder result) bidder)
    false))

(define-read-only (get-current-price (auction-id uint))
  (match (map-get? auctions { auction-id: auction-id })
    auction (get current-highest-bid auction)
    u0))

(define-read-only (get-time-remaining (auction-id uint))
  (match (map-get? auctions { auction-id: auction-id })
    auction (let ((remaining (- (get end-block auction) stacks-block-height)))
              (if (> remaining u0) remaining u0))
    u0))

;; ----------------------------
;; Administrative Functions
;; ----------------------------
(define-public (collect-platform-fees (recipient principal))
  (let ((fees (var-get platform-fees)))
    (begin
      (asserts! (> fees u0) ERR-INVALID-AMOUNT)
      (try! (as-contract (stx-transfer? fees (as-contract tx-sender) recipient)))
      (var-set platform-fees u0)
      (ok fees))))

;; ----------------------------
;; End of Contract
