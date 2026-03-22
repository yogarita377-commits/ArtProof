;; ArtProof - AI-Generated NFT Verification Contract
;; A comprehensive system for verifying and minting AI-generated art NFTs
;; Ensures originality, tracks provenance, and manages creator authentication

;; ====================================
;; CONSTANTS
;; ====================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-AUTHORIZED (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-NOT-FOUND (err u103))
(define-constant ERR-INVALID-METADATA (err u104))
(define-constant ERR-NOT-VERIFIED (err u105))
(define-constant ERR-TRANSFER-FAILED (err u106))
(define-constant ERR-INSUFFICIENT-FUNDS (err u107))
(define-constant ERR-ALREADY-VERIFIED (err u108))
(define-constant ERR-INVALID-CREATOR (err u109))

;; Verification status constants
(define-constant STATUS-PENDING u0)
(define-constant STATUS-VERIFIED u1)
(define-constant STATUS-REJECTED u2)

;; Fee constants (in microSTX)
(define-constant VERIFICATION-FEE u1000000) ;; 1 STX
(define-constant MINTING-FEE u2000000)      ;; 2 STX
(define-constant ROYALTY-PERCENTAGE u500)   ;; 5%

;; ====================================
;; DATA MAPS AND VARIABLES
;; ====================================

;; Global counters
(define-data-var next-artwork-id uint u1)
(define-data-var next-creator-id uint u1)
(define-data-var total-verified-artworks uint u0)
(define-data-var contract-balance uint u0)

;; Creator profiles
(define-map creators
  { creator-id: uint }
  {
    wallet-address: principal,
    name: (string-ascii 64),
    bio: (string-utf8 256),
    reputation-score: uint,
    total-artworks: uint,
    verified-creator: bool,
    joined-at: uint
  }
)

;; Creator lookup by wallet address
(define-map creator-by-address
  { address: principal }
  { creator-id: uint }
)

;; AI Artwork registry
(define-map artworks
  { artwork-id: uint }
  {
    creator-id: uint,
    title: (string-utf8 128),
    description: (string-utf8 512),
    image-hash: (buff 32),
    metadata-uri: (string-ascii 256),
    ai-model-info: (string-utf8 128),
    creation-timestamp: uint,
    verification-status: uint,
    verified-at: uint,
    royalty-percentage: uint,
    original-price: uint
  }
)

;; Artwork hash registry for originality checking
(define-map artwork-hashes
  { image-hash: (buff 32) }
  { artwork-id: uint, registered-at: uint }
)

;; NFT ownership and metadata
(define-map nft-tokens
  { token-id: uint }
  {
    artwork-id: uint,
    owner: principal,
    minted-at: uint,
    last-sale-price: uint
  }
)

;; NFT ownership lookup
(define-map token-owners
  { token-id: uint }
  { owner: principal }
)

;; Verification history
(define-map verification-history
  { artwork-id: uint, attempt: uint }
  {
    verifier: principal,
    status: uint,
    timestamp: uint,
    notes: (string-utf8 256)
  }
)

;; Artwork verification attempts counter
(define-map artwork-verification-attempts
  { artwork-id: uint }
  { count: uint }
)

;; Creator earnings tracking
(define-map creator-earnings
  { creator-id: uint }
  {
    total-earned: uint,
    royalties-earned: uint,
    total-sales: uint
  }
)

;; ====================================
;; PRIVATE FUNCTIONS
;; ====================================

;; Generate unique hash for artwork verification
(define-private (generate-artwork-hash (title (string-utf8 128)) (creator principal) (timestamp uint))
  (keccak256 (concat 
    (concat (unwrap-panic (to-consensus-buff? title)) (unwrap-panic (to-consensus-buff? creator)))
    (unwrap-panic (to-consensus-buff? timestamp))
  ))
)

;; Validate metadata requirements
(define-private (validate-artwork-metadata (title (string-utf8 128)) (description (string-utf8 512)) (image-hash (buff 32)))
  (and
    (> (len title) u0)
    (> (len description) u0)
    (is-eq (len image-hash) u32)
  )
)

;; Calculate royalty amount
(define-private (calculate-royalty (sale-price uint) (royalty-percentage uint))
  (/ (* sale-price royalty-percentage) u10000)
)

;; Update creator reputation based on verification success
(define-private (update-creator-reputation (creator-id uint) (verification-success bool))
  (let (
    (current-creator (unwrap! (map-get? creators { creator-id: creator-id }) (err u404)))
    (reputation-change (if verification-success u10 u5))
    (new-reputation (+ (get reputation-score current-creator) reputation-change))
  )
    (map-set creators
      { creator-id: creator-id }
      (merge current-creator { reputation-score: new-reputation })
    )
    (ok new-reputation)
  )
)

;; Check if caller is contract owner
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

;; ====================================
;; PUBLIC FUNCTIONS - CREATOR MANAGEMENT
;; ====================================

;; Register a new creator profile
(define-public (register-creator (name (string-ascii 64)) (bio (string-utf8 256)))
  (let (
    (creator-id (var-get next-creator-id))
  )
    (asserts! (is-none (map-get? creator-by-address { address: tx-sender })) ERR-ALREADY-EXISTS)
    (asserts! (> (len name) u0) ERR-INVALID-METADATA)
    
    ;; Create creator profile
    (map-set creators
      { creator-id: creator-id }
      {
        wallet-address: tx-sender,
        name: name,
        bio: bio,
        reputation-score: u0,
        total-artworks: u0,
        verified-creator: false,
        joined-at: u0
      }
    )
    
    ;; Create address lookup
    (map-set creator-by-address
      { address: tx-sender }
      { creator-id: creator-id }
    )
    
    ;; Initialize earnings tracking
    (map-set creator-earnings
      { creator-id: creator-id }
      {
        total-earned: u0,
        royalties-earned: u0,
        total-sales: u0
      }
    )
    
    ;; Update counter
    (var-set next-creator-id (+ creator-id u1))
    (ok creator-id)
  )
)

;; ====================================
;; PUBLIC FUNCTIONS - ARTWORK MANAGEMENT
;; ====================================

;; Register new AI artwork for verification
(define-public (register-artwork 
    (title (string-utf8 128))
    (description (string-utf8 512))
    (image-hash (buff 32))
    (metadata-uri (string-ascii 256))
    (ai-model-info (string-utf8 128))
    (royalty-percentage uint)
  )
  (let (
    (artwork-id (var-get next-artwork-id))
    (creator-lookup (unwrap! (map-get? creator-by-address { address: tx-sender }) ERR-NOT-FOUND))
    (creator-id (get creator-id creator-lookup))
  )
    ;; Validation checks
    (asserts! (validate-artwork-metadata title description image-hash) ERR-INVALID-METADATA)
    (asserts! (<= royalty-percentage u2000) ERR-INVALID-METADATA) ;; Max 20% royalty
    (asserts! (is-none (map-get? artwork-hashes { image-hash: image-hash })) ERR-ALREADY-EXISTS)
    
    ;; Pay verification fee
    (try! (stx-transfer? VERIFICATION-FEE tx-sender CONTRACT-OWNER))
    
    ;; Register artwork
    (map-set artworks
      { artwork-id: artwork-id }
      {
        creator-id: creator-id,
        title: title,
        description: description,
        image-hash: image-hash,
        metadata-uri: metadata-uri,
        ai-model-info: ai-model-info,
        creation-timestamp: u0,
        verification-status: STATUS-PENDING,
        verified-at: u0,
        royalty-percentage: royalty-percentage,
        original-price: u0
      }
    )
    
    ;; Register hash
    (map-set artwork-hashes
      { image-hash: image-hash }
      { artwork-id: artwork-id, registered-at: u0 }
    )
    
    ;; Initialize verification attempts
    (map-set artwork-verification-attempts
      { artwork-id: artwork-id }
      { count: u0 }
    )
    
    ;; Update counters
    (var-set next-artwork-id (+ artwork-id u1))
    
    ;; Update creator stats
    (let (
      (current-creator (unwrap-panic (map-get? creators { creator-id: creator-id })))
    )
      (map-set creators
        { creator-id: creator-id }
        (merge current-creator { total-artworks: (+ (get total-artworks current-creator) u1) })
      )
    )
    
    (ok artwork-id)
  )
)

;; Verify artwork originality (admin function)
(define-public (verify-artwork (artwork-id uint) (approve bool) (notes (string-utf8 256)))
  (let (
    (artwork (unwrap! (map-get? artworks { artwork-id: artwork-id }) ERR-NOT-FOUND))
    (attempts (default-to { count: u0 } (map-get? artwork-verification-attempts { artwork-id: artwork-id })))
    (attempt-number (+ (get count attempts) u1))
    (new-status (if approve STATUS-VERIFIED STATUS-REJECTED))
  )
    ;; Only contract owner can verify
    (asserts! (is-contract-owner) ERR-OWNER-ONLY)
    (asserts! (is-eq (get verification-status artwork) STATUS-PENDING) ERR-ALREADY-VERIFIED)
    
    ;; Update artwork status
    (map-set artworks
      { artwork-id: artwork-id }
      (merge artwork {
        verification-status: new-status,
        verified-at: (if approve u1 u0)
      })
    )
    
    ;; Record verification history
    (map-set verification-history
      { artwork-id: artwork-id, attempt: attempt-number }
      {
        verifier: tx-sender,
        status: new-status,
        timestamp: u0,
        notes: notes
      }
    )
    
    ;; Update attempt counter
    (map-set artwork-verification-attempts
      { artwork-id: artwork-id }
      { count: attempt-number }
    )
    
    ;; Update statistics and creator reputation
    (if approve
      (begin
        (var-set total-verified-artworks (+ (var-get total-verified-artworks) u1))
        (try! (update-creator-reputation (get creator-id artwork) true))
      )
      (try! (update-creator-reputation (get creator-id artwork) false))
    )
    
    (ok new-status)
  )
)

;; Mint NFT for verified artwork
(define-public (mint-verified-nft (artwork-id uint) (price uint))
  (let (
    (artwork (unwrap! (map-get? artworks { artwork-id: artwork-id }) ERR-NOT-FOUND))
    (creator-lookup (unwrap! (map-get? creators { creator-id: (get creator-id artwork) }) ERR-NOT-FOUND))
    (creator-address (get wallet-address creator-lookup))
  )
    ;; Validation checks
    (asserts! (is-eq (get verification-status artwork) STATUS-VERIFIED) ERR-NOT-VERIFIED)
    (asserts! (is-eq tx-sender creator-address) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? nft-tokens { token-id: artwork-id })) ERR-ALREADY-EXISTS)
    
    ;; Pay minting fee
    (try! (stx-transfer? MINTING-FEE tx-sender CONTRACT-OWNER))
    
    ;; Mint NFT
    (map-set nft-tokens
      { token-id: artwork-id }
      {
        artwork-id: artwork-id,
        owner: creator-address,
        minted-at: u0,
        last-sale-price: price
      }
    )
    
    ;; Set ownership
    (map-set token-owners
      { token-id: artwork-id }
      { owner: creator-address }
    )
    
    ;; Update artwork with price
    (map-set artworks
      { artwork-id: artwork-id }
      (merge artwork { original-price: price })
    )
    
    (ok artwork-id)
  )
)

;; ====================================
;; PUBLIC FUNCTIONS - NFT OPERATIONS
;; ====================================

;; Transfer NFT ownership
(define-public (transfer-nft (token-id uint) (recipient principal))
  (let (
    (token (unwrap! (map-get? nft-tokens { token-id: token-id }) ERR-NOT-FOUND))
    (current-owner (get owner token))
  )
    (asserts! (is-eq tx-sender current-owner) ERR-NOT-AUTHORIZED)
    
    ;; Update token ownership
    (map-set nft-tokens
      { token-id: token-id }
      (merge token { owner: recipient })
    )
    
    ;; Update owner lookup
    (map-set token-owners
      { token-id: token-id }
      { owner: recipient }
    )
    
    (ok true)
  )
)

;; Buy NFT with royalty distribution
(define-public (buy-nft (token-id uint) (offered-price uint))
  (let (
    (token (unwrap! (map-get? nft-tokens { token-id: token-id }) ERR-NOT-FOUND))
    (artwork (unwrap! (map-get? artworks { artwork-id: (get artwork-id token) }) ERR-NOT-FOUND))
    (creator-info (unwrap! (map-get? creators { creator-id: (get creator-id artwork) }) ERR-NOT-FOUND))
    (current-owner (get owner token))
    (creator-address (get wallet-address creator-info))
    (royalty-amount (calculate-royalty offered-price (get royalty-percentage artwork)))
    (seller-amount (- offered-price royalty-amount))
  )
    (asserts! (not (is-eq tx-sender current-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (> offered-price u0) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer payment to seller
    (try! (stx-transfer? seller-amount tx-sender current-owner))
    
    ;; Transfer royalty to creator (if not the seller)
    (if (not (is-eq current-owner creator-address))
      (try! (stx-transfer? royalty-amount tx-sender creator-address))
      true
    )
    
    ;; Update token ownership
    (map-set nft-tokens
      { token-id: token-id }
      (merge token { 
        owner: tx-sender,
        last-sale-price: offered-price
      })
    )
    
    ;; Update owner lookup
    (map-set token-owners
      { token-id: token-id }
      { owner: tx-sender }
    )
    
    ;; Update creator earnings
    (let (
      (current-earnings (default-to { total-earned: u0, royalties-earned: u0, total-sales: u0 }
                                   (map-get? creator-earnings { creator-id: (get creator-id artwork) })))
    )
      (map-set creator-earnings
        { creator-id: (get creator-id artwork) }
        {
          total-earned: (+ (get total-earned current-earnings) 
                          (if (is-eq current-owner creator-address) offered-price royalty-amount)),
          royalties-earned: (+ (get royalties-earned current-earnings) 
                              (if (is-eq current-owner creator-address) u0 royalty-amount)),
          total-sales: (+ (get total-sales current-earnings) u1)
        }
      )
    )
    
    (ok true)
  )
)

;; ====================================
;; READ-ONLY FUNCTIONS
;; ====================================

;; Get artwork information
(define-read-only (get-artwork-info (artwork-id uint))
  (map-get? artworks { artwork-id: artwork-id })
)

;; Get creator information
(define-read-only (get-creator-info (creator-id uint))
  (map-get? creators { creator-id: creator-id })
)

;; Get creator by address
(define-read-only (get-creator-by-address (address principal))
  (map-get? creator-by-address { address: address })
)

;; Check if artwork is verified
(define-read-only (is-artwork-verified (artwork-id uint))
  (match (map-get? artworks { artwork-id: artwork-id })
    artwork (is-eq (get verification-status artwork) STATUS-VERIFIED)
    false
  )
)

;; Get NFT token information
(define-read-only (get-nft-info (token-id uint))
  (map-get? nft-tokens { token-id: token-id })
)

;; Get NFT owner
(define-read-only (get-nft-owner (token-id uint))
  (map-get? token-owners { token-id: token-id })
)

;; Check artwork originality by hash
(define-read-only (check-artwork-originality (image-hash (buff 32)))
  (map-get? artwork-hashes { image-hash: image-hash })
)

;; Get verification history
(define-read-only (get-verification-history (artwork-id uint) (attempt uint))
  (map-get? verification-history { artwork-id: artwork-id, attempt: attempt })
)

;; Get creator earnings
(define-read-only (get-creator-earnings (creator-id uint))
  (map-get? creator-earnings { creator-id: creator-id })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-creators: (- (var-get next-creator-id) u1),
    total-artworks: (- (var-get next-artwork-id) u1),
    total-verified: (var-get total-verified-artworks),
    contract-balance: (var-get contract-balance)
  }
)

;; Calculate royalty amount for a given price
(define-read-only (calculate-royalty-amount (artwork-id uint) (sale-price uint))
  (match (map-get? artworks { artwork-id: artwork-id })
    artwork (ok (calculate-royalty sale-price (get royalty-percentage artwork)))
    ERR-NOT-FOUND
  )
)

