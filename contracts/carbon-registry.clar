;; title: Carbon Registry Contract
;; version: 1.0.0
;; summary: Carbon offset project registration and credit management
;; description: Handles registration of verified carbon offset projects, minting of credits, and ownership tracking

;; No traits or cross-contract calls per requirements

;; ----------------------------
;; Constants
;; ----------------------------
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-PROJECT-NOT-FOUND (err u101))
(define-constant ERR-CREDIT-NOT-FOUND (err u102))
(define-constant ERR-INSUFFICIENT-CREDITS (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-PROJECT-ALREADY-EXISTS (err u105))
(define-constant ERR-INVALID-PROJECT-DATA (err u106))
(define-constant ERR-CREDIT-ALREADY-EXISTS (err u107))
(define-constant ERR-SELF-TRANSFER (err u108))
(define-constant ERR-ZERO-AMOUNT (err u109))
(define-constant ERR-INVALID-VINTAGE (err u110))

(define-constant MAX-PROJECT-ID u999999)
(define-constant MAX-CREDIT-ID u999999999)
(define-constant MIN-VINTAGE-YEAR u2020)
(define-constant MAX-VINTAGE-YEAR u2030)
(define-constant REGISTRY-OWNER tx-sender)

;; ----------------------------
;; Data Variables
;; ----------------------------
(define-data-var next-project-id uint u1)
(define-data-var next-credit-id uint u1)
(define-data-var total-projects uint u0)
(define-data-var total-credits-minted uint u0)
(define-data-var registry-active bool true)

;; ----------------------------
;; Data Maps
;; ----------------------------
;; Carbon offset projects registry
(define-map projects
  { project-id: uint }
  { 
    developer: principal,
    name: (string-ascii 128),
    location: (string-ascii 64),
    project-type: (string-ascii 32),
    verification-standard: (string-ascii 32),
    vintage-year: uint,
    total-credits: uint,
    credits-issued: uint,
    verified: bool,
    active: bool,
    created-at: uint
  })

;; Carbon credits tracking
(define-map credits
  { credit-id: uint }
  {
    project-id: uint,
    owner: principal,
    quantity: uint,
    vintage-year: uint,
    serial-number: (string-ascii 64),
    retired: bool,
    created-at: uint
  })

;; Project ownership and authorization
(define-map project-developers
  { developer: principal, project-id: uint }
  { authorized: bool })

;; Credit balances by owner and project
(define-map credit-balances
  { owner: principal, project-id: uint }
  { balance: uint })

;; Retired credits tracking
(define-map retired-credits
  { owner: principal, project-id: uint }
  { quantity: uint, retired-at: uint })

;; ----------------------------
;; Private Helper Functions
;; ----------------------------
(define-private (is-registry-owner)
  (is-eq tx-sender REGISTRY-OWNER))

(define-private (is-project-developer (project-id uint))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) false)))
    (is-eq tx-sender (get developer project))))

(define-private (validate-vintage-year (year uint))
  (and (>= year MIN-VINTAGE-YEAR) (<= year MAX-VINTAGE-YEAR)))

(define-private (project-exists (project-id uint))
  (is-some (map-get? projects { project-id: project-id })))

(define-private (credit-exists (credit-id uint))
  (is-some (map-get? credits { credit-id: credit-id })))

;; ----------------------------
;; Project Management Functions
;; ----------------------------
(define-public (register-project 
  (name (string-ascii 128))
  (location (string-ascii 64))
  (project-type (string-ascii 32))
  (verification-standard (string-ascii 32))
  (vintage-year uint)
  (total-credits uint))
  (let ((project-id (var-get next-project-id)))
    (begin
      (asserts! (var-get registry-active) ERR-NOT-AUTHORIZED)
      (asserts! (validate-vintage-year vintage-year) ERR-INVALID-VINTAGE)
      (asserts! (> total-credits u0) ERR-INVALID-AMOUNT)
      (asserts! (> (len name) u0) ERR-INVALID-PROJECT-DATA)
      (asserts! (<= project-id MAX-PROJECT-ID) ERR-INVALID-PROJECT-DATA)
      
      (map-set projects { project-id: project-id }
        { developer: tx-sender,
          name: name,
          location: location,
          project-type: project-type,
          verification-standard: verification-standard,
          vintage-year: vintage-year,
          total-credits: total-credits,
          credits-issued: u0,
          verified: false,
          active: true,
          created-at: stacks-block-height })
      
      (map-set project-developers { developer: tx-sender, project-id: project-id }
        { authorized: true })
      
      (var-set next-project-id (+ project-id u1))
      (var-set total-projects (+ (var-get total-projects) u1))
      (ok project-id))))

(define-public (verify-project (project-id uint))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND)))
    (begin
      (asserts! (is-registry-owner) ERR-NOT-AUTHORIZED)
      (map-set projects { project-id: project-id }
        (merge project { verified: true }))
      (ok true))))

(define-public (deactivate-project (project-id uint))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND)))
    (begin
      (asserts! (or (is-registry-owner) (is-project-developer project-id)) ERR-NOT-AUTHORIZED)
      (map-set projects { project-id: project-id }
        (merge project { active: false }))
      (ok true))))

;; ----------------------------
;; Credit Management Functions
;; ----------------------------
(define-public (mint-credits 
  (project-id uint)
  (quantity uint)
  (serial-number (string-ascii 64)))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND))
        (credit-id (var-get next-credit-id)))
    (begin
      (asserts! (is-project-developer project-id) ERR-NOT-AUTHORIZED)
      (asserts! (get verified project) ERR-NOT-AUTHORIZED)
      (asserts! (get active project) ERR-NOT-AUTHORIZED)
      (asserts! (> quantity u0) ERR-ZERO-AMOUNT)
      (asserts! (<= credit-id MAX-CREDIT-ID) ERR-INVALID-AMOUNT)
      (asserts! (<= (+ (get credits-issued project) quantity) (get total-credits project)) ERR-INSUFFICIENT-CREDITS)
      
      ;; Create credit entry
      (map-set credits { credit-id: credit-id }
        { project-id: project-id,
          owner: tx-sender,
          quantity: quantity,
          vintage-year: (get vintage-year project),
          serial-number: serial-number,
          retired: false,
          created-at: stacks-block-height })
      
      ;; Update project credits issued
      (map-set projects { project-id: project-id }
        (merge project { credits-issued: (+ (get credits-issued project) quantity) }))
      
      ;; Update owner balance
      (let ((current-balance (default-to u0 (get balance (map-get? credit-balances { owner: tx-sender, project-id: project-id })))))
        (map-set credit-balances { owner: tx-sender, project-id: project-id }
          { balance: (+ current-balance quantity) }))
      
      (var-set next-credit-id (+ credit-id u1))
      (var-set total-credits-minted (+ (var-get total-credits-minted) quantity))
      (ok credit-id))))

(define-public (transfer-credits 
  (recipient principal)
  (project-id uint)
  (quantity uint))
  (let ((sender-balance (default-to u0 (get balance (map-get? credit-balances { owner: tx-sender, project-id: project-id }))))
        (recipient-balance (default-to u0 (get balance (map-get? credit-balances { owner: recipient, project-id: project-id })))))
    (begin
      (asserts! (project-exists project-id) ERR-PROJECT-NOT-FOUND)
      (asserts! (not (is-eq tx-sender recipient)) ERR-SELF-TRANSFER)
      (asserts! (> quantity u0) ERR-ZERO-AMOUNT)
      (asserts! (>= sender-balance quantity) ERR-INSUFFICIENT-CREDITS)
      
      ;; Update sender balance
      (map-set credit-balances { owner: tx-sender, project-id: project-id }
        { balance: (- sender-balance quantity) })
      
      ;; Update recipient balance
      (map-set credit-balances { owner: recipient, project-id: project-id }
        { balance: (+ recipient-balance quantity) })
      
      (ok true))))

(define-public (retire-credits 
  (project-id uint)
  (quantity uint))
  (let ((owner-balance (default-to u0 (get balance (map-get? credit-balances { owner: tx-sender, project-id: project-id }))))
        (current-retired (default-to u0 (get quantity (map-get? retired-credits { owner: tx-sender, project-id: project-id })))))
    (begin
      (asserts! (project-exists project-id) ERR-PROJECT-NOT-FOUND)
      (asserts! (> quantity u0) ERR-ZERO-AMOUNT)
      (asserts! (>= owner-balance quantity) ERR-INSUFFICIENT-CREDITS)
      
      ;; Update owner balance
      (map-set credit-balances { owner: tx-sender, project-id: project-id }
        { balance: (- owner-balance quantity) })
      
      ;; Track retired credits
      (map-set retired-credits { owner: tx-sender, project-id: project-id }
        { quantity: (+ current-retired quantity), retired-at: stacks-block-height })
      
      (ok quantity))))

;; ----------------------------
;; Read-Only Functions
;; ----------------------------
(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id }))

(define-read-only (get-credit (credit-id uint))
  (map-get? credits { credit-id: credit-id }))

(define-read-only (get-credit-balance (owner principal) (project-id uint))
  (default-to u0 (get balance (map-get? credit-balances { owner: owner, project-id: project-id }))))

(define-read-only (get-retired-credits (owner principal) (project-id uint))
  (map-get? retired-credits { owner: owner, project-id: project-id }))

(define-read-only (get-registry-stats)
  (ok {
    total-projects: (var-get total-projects),
    total-credits-minted: (var-get total-credits-minted),
    next-project-id: (var-get next-project-id),
    next-credit-id: (var-get next-credit-id),
    registry-active: (var-get registry-active)
  }))

(define-read-only (is-project-verified (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project (get verified project)
    false))

;; ----------------------------
;; Administrative Functions
;; ----------------------------
(define-public (toggle-registry-status)
  (begin
    (asserts! (is-registry-owner) ERR-NOT-AUTHORIZED)
    (var-set registry-active (not (var-get registry-active)))
    (ok (var-get registry-active))))

;; ----------------------------
;; End of Contract
