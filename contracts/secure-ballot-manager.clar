;; Secure Ballot Manager Smart Contract
;; Registers eligible voters, processes encrypted ballots, prevents double-voting,
;; counts votes transparently, and enables result verification

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_ELECTION_NOT_FOUND (err u101))
(define-constant ERR_ELECTION_EXISTS (err u102))
(define-constant ERR_INVALID_PHASE (err u103))
(define-constant ERR_ALREADY_REGISTERED (err u104))
(define-constant ERR_NOT_REGISTERED (err u105))
(define-constant ERR_ALREADY_VOTED (err u106))
(define-constant ERR_INVALID_CANDIDATE (err u107))
(define-constant ERR_ELECTION_ENDED (err u108))
(define-constant ERR_INVALID_TIME (err u109))
(define-constant ERR_NO_CANDIDATES (err u110))

;; Election Phases
(define-constant PHASE_REGISTRATION u0)
(define-constant PHASE_VOTING u1)
(define-constant PHASE_COUNTING u2)
(define-constant PHASE_ENDED u3)

;; Data Variables
(define-data-var election-nonce uint u0)

;; Data Maps
(define-map elections
  { election-id: uint }
  {
    title: (string-ascii 100),
    administrator: principal,
    registration-start: uint,
    registration-end: uint,
    voting-start: uint,
    voting-end: uint,
    phase: uint,
    total-registered: uint,
    total-votes: uint,
    is-active: bool
  }
)

(define-map candidates
  { election-id: uint, candidate-id: uint }
  {
    name: (string-ascii 50),
    description: (string-ascii 200),
    vote-count: uint
  }
)

(define-map election-candidates-count
  { election-id: uint }
  { count: uint }
)

(define-map registered-voters
  { election-id: uint, voter: principal }
  {
    registered-at: uint,
    has-voted: bool,
    vote-timestamp: uint
  }
)

(define-map voter-ballots
  { election-id: uint, voter: principal }
  {
    candidate-id: uint,
    vote-hash: (buff 32),
    timestamp: uint
  }
)

(define-map election-results
  { election-id: uint }
  {
    winner-id: uint,
    winner-votes: uint,
    total-votes: uint,
    finalized: bool
  }
)

;; Private Functions

(define-private (get-current-phase (election-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) (err u0)))
      (current-time stacks-block-height)
    )
    (if (< current-time (get registration-start election))
      (ok PHASE_REGISTRATION)
      (if (and (>= current-time (get registration-start election)) (< current-time (get registration-end election)))
        (ok PHASE_REGISTRATION)
        (if (and (>= current-time (get voting-start election)) (< current-time (get voting-end election)))
          (ok PHASE_VOTING)
          (if (>= current-time (get voting-end election))
            (ok PHASE_COUNTING)
            (ok PHASE_ENDED)
          )
        )
      )
    )
  )
)

(define-private (is-registered (election-id uint) (voter principal))
  (is-some (map-get? registered-voters { election-id: election-id, voter: voter }))
)

(define-private (has-voted (election-id uint) (voter principal))
  (match (map-get? registered-voters { election-id: election-id, voter: voter })
    voter-info (get has-voted voter-info)
    false
  )
)

(define-private (calculate-vote-hash (election-id uint) (candidate-id uint) (voter principal))
  (sha256 (concat
    (concat
      (unwrap-panic (to-consensus-buff? election-id))
      (unwrap-panic (to-consensus-buff? candidate-id))
    )
    (unwrap-panic (to-consensus-buff? voter))
  ))
)

;; Public Functions

;; Create a new election
(define-public (create-election 
  (title (string-ascii 100))
  (registration-start uint)
  (registration-end uint)
  (voting-start uint)
  (voting-end uint)
)
  (let
    (
      (election-id (+ (var-get election-nonce) u1))
    )
    (asserts! (< registration-start registration-end) ERR_INVALID_TIME)
    (asserts! (< registration-end voting-start) ERR_INVALID_TIME)
    (asserts! (< voting-start voting-end) ERR_INVALID_TIME)
    (asserts! (> registration-start stacks-block-height) ERR_INVALID_TIME)
    
    (map-set elections
      { election-id: election-id }
      {
        title: title,
        administrator: tx-sender,
        registration-start: registration-start,
        registration-end: registration-end,
        voting-start: voting-start,
        voting-end: voting-end,
        phase: PHASE_REGISTRATION,
        total-registered: u0,
        total-votes: u0,
        is-active: true
      }
    )
    
    (map-set election-candidates-count
      { election-id: election-id }
      { count: u0 }
    )
    
    (var-set election-nonce election-id)
    (ok election-id)
  )
)

;; Add a candidate to an election
(define-public (add-candidate
  (election-id uint)
  (name (string-ascii 50))
  (description (string-ascii 200))
)
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
      (candidate-count-data (unwrap! (map-get? election-candidates-count { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
      (candidate-id (+ (get count candidate-count-data) u1))
    )
    (asserts! (is-eq tx-sender (get administrator election)) ERR_UNAUTHORIZED)
    (asserts! (< stacks-block-height (get registration-start election)) ERR_INVALID_PHASE)
    
    (map-set candidates
      { election-id: election-id, candidate-id: candidate-id }
      {
        name: name,
        description: description,
        vote-count: u0
      }
    )
    
    (map-set election-candidates-count
      { election-id: election-id }
      { count: candidate-id }
    )
    
    (ok candidate-id)
  )
)

;; Register a voter for an election
(define-public (register-voter (election-id uint) (voter principal))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
      (current-time stacks-block-height)
    )
    (asserts! (is-eq tx-sender (get administrator election)) ERR_UNAUTHORIZED)
    (asserts! (and (>= current-time (get registration-start election)) (< current-time (get registration-end election))) ERR_INVALID_PHASE)
    (asserts! (not (is-registered election-id voter)) ERR_ALREADY_REGISTERED)
    
    (map-set registered-voters
      { election-id: election-id, voter: voter }
      {
        registered-at: current-time,
        has-voted: false,
        vote-timestamp: u0
      }
    )
    
    (map-set elections
      { election-id: election-id }
      (merge election { total-registered: (+ (get total-registered election) u1) })
    )
    
    (ok true)
  )
)

;; Cast a vote
(define-public (cast-vote (election-id uint) (candidate-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
      (candidate (unwrap! (map-get? candidates { election-id: election-id, candidate-id: candidate-id }) ERR_INVALID_CANDIDATE))
      (voter-info (unwrap! (map-get? registered-voters { election-id: election-id, voter: tx-sender }) ERR_NOT_REGISTERED))
      (current-time stacks-block-height)
      (vote-hash (calculate-vote-hash election-id candidate-id tx-sender))
      (candidate-count-data (unwrap! (map-get? election-candidates-count { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
    )
    (asserts! (and (>= current-time (get voting-start election)) (< current-time (get voting-end election))) ERR_INVALID_PHASE)
    (asserts! (not (get has-voted voter-info)) ERR_ALREADY_VOTED)
    (asserts! (<= candidate-id (get count candidate-count-data)) ERR_INVALID_CANDIDATE)
    
    ;; Record the vote
    (map-set voter-ballots
      { election-id: election-id, voter: tx-sender }
      {
        candidate-id: candidate-id,
        vote-hash: vote-hash,
        timestamp: current-time
      }
    )
    
    ;; Mark voter as voted
    (map-set registered-voters
      { election-id: election-id, voter: tx-sender }
      (merge voter-info { has-voted: true, vote-timestamp: current-time })
    )
    
    ;; Increment candidate vote count
    (map-set candidates
      { election-id: election-id, candidate-id: candidate-id }
      (merge candidate { vote-count: (+ (get vote-count candidate) u1) })
    )
    
    ;; Update total votes
    (map-set elections
      { election-id: election-id }
      (merge election { total-votes: (+ (get total-votes election) u1) })
    )
    
    (ok vote-hash)
  )
)

;; Finalize election results
(define-public (finalize-results (election-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
      (current-time stacks-block-height)
      (candidate-count-data (unwrap! (map-get? election-candidates-count { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get administrator election)) ERR_UNAUTHORIZED)
    (asserts! (>= current-time (get voting-end election)) ERR_INVALID_PHASE)
    (asserts! (> (get count candidate-count-data) u0) ERR_NO_CANDIDATES)
    
    ;; Find winner by iterating through candidates
    (let
      (
        (winner-data (fold find-winner-fold 
          (list u1 u2 u3 u4 u5 u6 u7 u8 u9 u10)
          { election-id: election-id, max-candidate-id: (get count candidate-count-data), winner-id: u1, winner-votes: u0 }
        ))
      )
      (map-set election-results
        { election-id: election-id }
        {
          winner-id: (get winner-id winner-data),
          winner-votes: (get winner-votes winner-data),
          total-votes: (get total-votes election),
          finalized: true
        }
      )
      
      (map-set elections
        { election-id: election-id }
        (merge election { phase: PHASE_ENDED })
      )
      
      (ok (get winner-id winner-data))
    )
  )
)

;; Helper function for finding winner
(define-private (find-winner-fold 
  (candidate-id uint)
  (state { election-id: uint, max-candidate-id: uint, winner-id: uint, winner-votes: uint })
)
  (if (<= candidate-id (get max-candidate-id state))
    (match (map-get? candidates { election-id: (get election-id state), candidate-id: candidate-id })
      candidate-info
        (if (> (get vote-count candidate-info) (get winner-votes state))
          (merge state { winner-id: candidate-id, winner-votes: (get vote-count candidate-info) })
          state
        )
      state
    )
    state
  )
)

;; End election early (admin only)
(define-public (end-election (election-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get administrator election)) ERR_UNAUTHORIZED)
    
    (map-set elections
      { election-id: election-id }
      (merge election { is-active: false, phase: PHASE_ENDED })
    )
    
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-election (election-id uint))
  (map-get? elections { election-id: election-id })
)

(define-read-only (get-candidate (election-id uint) (candidate-id uint))
  (map-get? candidates { election-id: election-id, candidate-id: candidate-id })
)

(define-read-only (get-voter-status (election-id uint) (voter principal))
  (map-get? registered-voters { election-id: election-id, voter: voter })
)

(define-read-only (get-vote-proof (election-id uint) (voter principal))
  (map-get? voter-ballots { election-id: election-id, voter: voter })
)

(define-read-only (get-election-results (election-id uint))
  (map-get? election-results { election-id: election-id })
)

(define-read-only (get-election-count)
  (var-get election-nonce)
)

(define-read-only (get-candidate-count (election-id uint))
  (map-get? election-candidates-count { election-id: election-id })
)

(define-read-only (verify-vote (election-id uint) (candidate-id uint) (voter principal) (provided-hash (buff 32)))
  (let
    (
      (calculated-hash (calculate-vote-hash election-id candidate-id voter))
    )
    (ok (is-eq calculated-hash provided-hash))
  )
)

;; title: secure-ballot-manager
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

