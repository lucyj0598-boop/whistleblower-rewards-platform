;; Whistleblower Rewards Platform
;; Anonymous corruption reporting with DAO verification and rewards

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-voted (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-voting-closed (err u105))
(define-constant err-voting-active (err u106))
(define-constant err-insufficient-funds (err u107))
(define-constant err-already-claimed (err u108))
(define-constant err-not-verified (err u109))
(define-constant err-invalid-amount (err u110))
(define-constant err-invalid-category (err u111))
(define-constant err-contract-paused (err u112))
(define-constant err-minimum-votes-not-met (err u113))
(define-constant err-invalid-severity (err u114))

;; Report status types
(define-constant status-submitted u1)
(define-constant status-under-review u2)
(define-constant status-verified u3)
(define-constant status-rejected u4)
(define-constant status-rewarded u5)

;; Category types
(define-constant category-financial-fraud u1)
(define-constant category-bribery u2)
(define-constant category-embezzlement u3)
(define-constant category-abuse-of-power u4)
(define-constant category-procurement-fraud u5)
(define-constant category-other u6)

;; Severity levels
(define-constant severity-low u1)
(define-constant severity-medium u2)
(define-constant severity-high u3)
(define-constant severity-critical u4)

;; Configuration
(define-data-var minimum-votes-required uint u5)
(define-data-var approval-threshold uint u60)
(define-data-var voting-period uint u10080) ;; ~7 days in blocks
(define-data-var base-reward-amount uint u1000000) ;; 1 STX in microSTX
(define-data-var platform-paused bool false)
(define-data-var next-report-id uint u1)
(define-data-var total-reward-pool uint u0)

;; Data structures
(define-map reports
  { report-id: uint }
  {
    submitter: principal,
    evidence-hash: (buff 32),
    category: uint,
    severity: uint,
    description: (string-ascii 500),
    submission-block: uint,
    status: uint,
    votes-for: uint,
    votes-against: uint,
    total-votes: uint,
    reward-amount: uint,
    claimed: bool,
    finalized-block: (optional uint)
  }
)

(define-map report-votes
  { report-id: uint, voter: principal }
  {
    vote-support: bool,
    vote-weight: uint,
    vote-block: uint
  }
)

(define-map voter-reputation
  { voter: principal }
  {
    total-votes: uint,
    correct-votes: uint,
    reputation-score: uint
  }
)

(define-map reward-pool-contributors
  { contributor: principal }
  {
    total-contributed: uint,
    contribution-count: uint
  }
)

(define-map report-evidence-details
  { report-id: uint }
  {
    additional-hash-1: (optional (buff 32)),
    additional-hash-2: (optional (buff 32)),
    witness-count: uint,
    document-count: uint
  }
)

;; Read-only functions
(define-read-only (get-report (report-id uint))
  (map-get? reports { report-id: report-id })
)

(define-read-only (get-vote (report-id uint) (voter principal))
  (map-get? report-votes { report-id: report-id, voter: voter })
)

(define-read-only (get-voter-reputation (voter principal))
  (default-to
    { total-votes: u0, correct-votes: u0, reputation-score: u0 }
    (map-get? voter-reputation { voter: voter })
  )
)

(define-read-only (get-platform-stats)
  {
    next-report-id: (var-get next-report-id),
    total-reward-pool: (var-get total-reward-pool),
    minimum-votes: (var-get minimum-votes-required),
    approval-threshold: (var-get approval-threshold),
    is-paused: (var-get platform-paused)
  }
)

(define-read-only (get-contributor-stats (contributor principal))
  (default-to
    { total-contributed: u0, contribution-count: u0 }
    (map-get? reward-pool-contributors { contributor: contributor })
  )
)

(define-read-only (calculate-reward-amount (severity uint))
  (let
    (
      (base-amount (var-get base-reward-amount))
    )
    (if (is-eq severity severity-low)
      base-amount
      (if (is-eq severity severity-medium)
        (* base-amount u2)
        (if (is-eq severity severity-high)
          (* base-amount u5)
          (* base-amount u10)
        )
      )
    )
  )
)

(define-read-only (is-voting-active (report-id uint))
  (match (map-get? reports { report-id: report-id })
    report-data
    (let
      (
        (current-block burn-block-height)
        (submission-block (get submission-block report-data))
        (period (var-get voting-period))
      )
      (and
        (is-eq (get status report-data) status-under-review)
        (< (- current-block submission-block) period)
      )
    )
    false
  )
)

(define-read-only (get-evidence-details (report-id uint))
  (map-get? report-evidence-details { report-id: report-id })
)

;; Public functions
(define-public (submit-report
    (evidence-hash (buff 32))
    (category uint)
    (severity uint)
    (description (string-ascii 500))
  )
  (let
    (
      (report-id (var-get next-report-id))
      (reward-amount (calculate-reward-amount severity))
    )
    (asserts! (not (var-get platform-paused)) err-contract-paused)
    (asserts! (and (>= category category-financial-fraud) (<= category category-other)) err-invalid-category)
    (asserts! (and (>= severity severity-low) (<= severity severity-critical)) err-invalid-severity)
    
    (map-set reports
      { report-id: report-id }
      {
        submitter: tx-sender,
        evidence-hash: evidence-hash,
        category: category,
        severity: severity,
        description: description,
        submission-block: burn-block-height,
        status: status-under-review,
        votes-for: u0,
        votes-against: u0,
        total-votes: u0,
        reward-amount: reward-amount,
        claimed: false,
        finalized-block: none
      }
    )
    
    (map-set report-evidence-details
      { report-id: report-id }
      {
        additional-hash-1: none,
        additional-hash-2: none,
        witness-count: u0,
        document-count: u1
      }
    )
    
    (var-set next-report-id (+ report-id u1))
    (ok report-id)
  )
)

(define-public (vote-on-report (report-id uint) (support bool) (vote-weight uint))
  (let
    (
      (report (unwrap! (map-get? reports { report-id: report-id }) err-not-found))
      (existing-vote (map-get? report-votes { report-id: report-id, voter: tx-sender }))
    )
    (asserts! (not (var-get platform-paused)) err-contract-paused)
    (asserts! (is-none existing-vote) err-already-voted)
    (asserts! (is-voting-active report-id) err-voting-closed)
    (asserts! (> vote-weight u0) err-invalid-amount)
    
    (map-set report-votes
      { report-id: report-id, voter: tx-sender }
      {
        vote-support: support,
        vote-weight: vote-weight,
        vote-block: burn-block-height
      }
    )
    
    (map-set reports
      { report-id: report-id }
      (merge report {
        votes-for: (if support (+ (get votes-for report) vote-weight) (get votes-for report)),
        votes-against: (if support (get votes-against report) (+ (get votes-against report) vote-weight)),
        total-votes: (+ (get total-votes report) vote-weight)
      })
    )
    
    (update-voter-reputation tx-sender)
    (ok true)
  )
)

(define-public (finalize-report (report-id uint))
  (let
    (
      (report (unwrap! (map-get? reports { report-id: report-id }) err-not-found))
      (min-votes (var-get minimum-votes-required))
      (threshold (var-get approval-threshold))
      (total-votes (get total-votes report))
      (votes-for (get votes-for report))
      (approval-percentage (if (> total-votes u0) (/ (* votes-for u100) total-votes) u0))
    )
    (asserts! (not (var-get platform-paused)) err-contract-paused)
    (asserts! (not (is-voting-active report-id)) err-voting-active)
    (asserts! (is-eq (get status report) status-under-review) err-invalid-status)
    (asserts! (>= total-votes min-votes) err-minimum-votes-not-met)
    
    (let
      (
        (new-status (if (>= approval-percentage threshold) status-verified status-rejected))
      )
      (map-set reports
        { report-id: report-id }
        (merge report {
          status: new-status,
          finalized-block: (some burn-block-height)
        })
      )
      (ok new-status)
    )
  )
)

(define-public (claim-reward (report-id uint))
  (let
    (
      (report (unwrap! (map-get? reports { report-id: report-id }) err-not-found))
      (reward-amount (get reward-amount report))
    )
    (asserts! (not (var-get platform-paused)) err-contract-paused)
    (asserts! (is-eq (get submitter report) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status report) status-verified) err-not-verified)
    (asserts! (not (get claimed report)) err-already-claimed)
    (asserts! (>= (var-get total-reward-pool) reward-amount) err-insufficient-funds)
    
    (var-set total-reward-pool (- (var-get total-reward-pool) reward-amount))
    
    (map-set reports
      { report-id: report-id }
      (merge report {
        claimed: true,
        status: status-rewarded
      })
    )
    
    (ok reward-amount)
  )
)

(define-public (contribute-to-pool (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    
    (var-set total-reward-pool (+ (var-get total-reward-pool) amount))
    
    (let
      (
        (contributor-stats (get-contributor-stats tx-sender))
      )
      (map-set reward-pool-contributors
        { contributor: tx-sender }
        {
          total-contributed: (+ (get total-contributed contributor-stats) amount),
          contribution-count: (+ (get contribution-count contributor-stats) u1)
        }
      )
    )
    
    (ok amount)
  )
)

(define-public (add-evidence (report-id uint) (additional-hash (buff 32)) (slot uint))
  (let
    (
      (report (unwrap! (map-get? reports { report-id: report-id }) err-not-found))
      (evidence (unwrap! (map-get? report-evidence-details { report-id: report-id }) err-not-found))
    )
    (asserts! (is-eq (get submitter report) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status report) status-under-review) err-invalid-status)
    
    (if (is-eq slot u1)
      (map-set report-evidence-details
        { report-id: report-id }
        (merge evidence {
          additional-hash-1: (some additional-hash),
          document-count: (+ (get document-count evidence) u1)
        })
      )
      (map-set report-evidence-details
        { report-id: report-id }
        (merge evidence {
          additional-hash-2: (some additional-hash),
          document-count: (+ (get document-count evidence) u1)
        })
      )
    )
    
    (ok true)
  )
)

(define-public (update-witness-count (report-id uint) (count uint))
  (let
    (
      (report (unwrap! (map-get? reports { report-id: report-id }) err-not-found))
      (evidence (unwrap! (map-get? report-evidence-details { report-id: report-id }) err-not-found))
    )
    (asserts! (is-eq (get submitter report) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status report) status-under-review) err-invalid-status)
    
    (map-set report-evidence-details
      { report-id: report-id }
      (merge evidence { witness-count: count })
    )
    
    (ok true)
  )
)

;; Admin functions
(define-public (set-minimum-votes (new-minimum uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-minimum u0) err-invalid-amount)
    (var-set minimum-votes-required new-minimum)
    (ok true)
  )
)

(define-public (set-approval-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (and (>= new-threshold u50) (<= new-threshold u100)) err-invalid-amount)
    (var-set approval-threshold new-threshold)
    (ok true)
  )
)

(define-public (set-voting-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-period u0) err-invalid-amount)
    (var-set voting-period new-period)
    (ok true)
  )
)

(define-public (set-base-reward (new-reward uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-reward u0) err-invalid-amount)
    (var-set base-reward-amount new-reward)
    (ok true)
  )
)

(define-public (toggle-platform-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set platform-paused (not (var-get platform-paused)))
    (ok (var-get platform-paused))
  )
)

;; Private functions
(define-private (update-voter-reputation (voter principal))
  (let
    (
      (current-rep (get-voter-reputation voter))
    )
    (map-set voter-reputation
      { voter: voter }
      {
        total-votes: (+ (get total-votes current-rep) u1),
        correct-votes: (get correct-votes current-rep),
        reputation-score: (calculate-reputation-score (+ (get total-votes current-rep) u1) (get correct-votes current-rep))
      }
    )
  )
)

(define-private (calculate-reputation-score (total uint) (correct uint))
  (if (is-eq total u0)
    u0
    (/ (* correct u100) total)
  )
)

;; title: whistleblower-platform
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

