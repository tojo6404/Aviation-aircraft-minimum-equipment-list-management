;; MEL Coordinator Contract
;; Manage MEL items, verify compliance, coordinate repairs, track extension limits, and ensure operational safety

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-overdue (err u104))
(define-constant err-max-extensions (err u105))
(define-constant err-invalid-category (err u106))
(define-constant err-already-closed (err u107))

;; Status constants
(define-constant status-active u1)
(define-constant status-scheduled u2)
(define-constant status-in-repair u3)
(define-constant status-closed u4)
(define-constant status-overdue u5)

;; Repair category intervals (in blocks/hours)
(define-constant category-a-interval u24)
(define-constant category-b-interval u72)  ;; 3 days
(define-constant category-c-interval u240) ;; 10 days
(define-constant category-d-interval u2880) ;; 120 days
(define-constant max-extensions u3)

;; Data Variables
(define-data-var mel-item-nonce uint u0)
(define-data-var extension-nonce uint u0)
(define-data-var total-mel-items uint u0)
(define-data-var total-overdue-items uint u0)

;; Data Maps
(define-map mel-items
  { item-id: uint }
  {
    aircraft-registration: (string-ascii 20),
    ata-chapter: (string-ascii 20),
    description: (string-ascii 200),
    mel-reference: (string-ascii 50),
    repair-category: (string-ascii 1),
    discovered-at: uint,
    repair-deadline: uint,
    status: uint,
    extension-count: uint,
    assigned-facility: (optional (string-ascii 100)),
    priority: uint,
    coordinator: principal,
    closed-at: (optional uint)
  }
)

(define-map aircraft-mel-status
  { aircraft: (string-ascii 20) }
  {
    active-items: uint,
    overdue-items: uint,
    category-a-count: uint,
    category-b-count: uint,
    category-c-count: uint,
    category-d-count: uint,
    flight-eligible: bool,
    last-updated: uint
  }
)

(define-map extensions
  { extension-id: uint }
  {
    item-id: uint,
    requested-by: principal,
    approved-by: (optional principal),
    justification: (string-ascii 300),
    old-deadline: uint,
    new-deadline: uint,
    extension-number: uint,
    approved-at: (optional uint),
    status: (string-ascii 20)
  }
)

(define-map maintenance-coordinators
  { coordinator: principal }
  { authorized: bool, specialization: (string-ascii 100) }
)

(define-map repair-facilities
  { facility-name: (string-ascii 100) }
  {
    authorized: bool,
    capabilities: (string-ascii 200),
    location: (string-ascii 100)
  }
)

(define-map compliance-records
  { aircraft: (string-ascii 20), check-time: uint }
  {
    compliant: bool,
    restrictions: (string-ascii 300),
    checked-by: principal,
    active-items-at-check: uint
  }
)

;; Private Helper Functions
(define-private (is-authorized (caller principal))
  (or 
    (is-eq caller contract-owner)
    (default-to false (get authorized (map-get? maintenance-coordinators { coordinator: caller })))
  )
)

(define-private (get-repair-interval (category (string-ascii 1)))
  (if (is-eq category "A")
    category-a-interval
    (if (is-eq category "B")
      category-b-interval
      (if (is-eq category "C")
        category-c-interval
        category-d-interval
      )
    )
  )
)

(define-private (is-overdue (deadline uint) (current-time uint))
  (> current-time deadline)
)

;; Administrative Functions
(define-public (add-maintenance-coordinator (coordinator principal) (specialization (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set maintenance-coordinators 
      { coordinator: coordinator } 
      { authorized: true, specialization: specialization }
    ))
  )
)

(define-public (remove-maintenance-coordinator (coordinator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-delete maintenance-coordinators { coordinator: coordinator }))
  )
)

(define-public (register-repair-facility (facility-name (string-ascii 100)) (capabilities (string-ascii 200)) (location (string-ascii 100)))
  (begin
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (ok (map-set repair-facilities
      { facility-name: facility-name }
      { authorized: true, capabilities: capabilities, location: location }
    ))
  )
)

;; MEL Item Management
(define-public (register-mel-item 
  (aircraft (string-ascii 20))
  (ata-chapter (string-ascii 20))
  (description (string-ascii 200))
  (mel-reference (string-ascii 50))
  (category (string-ascii 1))
  (discovered-at uint))
  (let
    (
      (item-id (+ (var-get mel-item-nonce) u1))
      (repair-interval (get-repair-interval category))
      (deadline (+ discovered-at repair-interval))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (or (is-eq category "A") (or (is-eq category "B") (or (is-eq category "C") (is-eq category "D")))) err-invalid-category)
    
    ;; Create MEL item
    (map-set mel-items
      { item-id: item-id }
      {
        aircraft-registration: aircraft,
        ata-chapter: ata-chapter,
        description: description,
        mel-reference: mel-reference,
        repair-category: category,
        discovered-at: discovered-at,
        repair-deadline: deadline,
        status: status-active,
        extension-count: u0,
        assigned-facility: none,
        priority: u3,
        coordinator: tx-sender,
        closed-at: none
      }
    )
    
    ;; Update aircraft status
    (update-aircraft-status aircraft)
    
    ;; Update counters
    (var-set mel-item-nonce item-id)
    (var-set total-mel-items (+ (var-get total-mel-items) u1))
    
    (ok item-id)
  )
)

(define-public (update-item-status (item-id uint) (new-status uint))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (not (is-eq (get status item) status-closed)) err-already-closed)
    
    (ok (map-set mel-items
      { item-id: item-id }
      (merge item { status: new-status })
    ))
  )
)

(define-public (assign-maintenance-priority (item-id uint) (priority uint))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    
    (ok (map-set mel-items
      { item-id: item-id }
      (merge item { priority: priority })
    ))
  )
)

(define-public (schedule-repair (item-id uint) (facility (string-ascii 100)))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-eq (get status item) status-active) err-invalid-status)
    
    (ok (map-set mel-items
      { item-id: item-id }
      (merge item { 
        status: status-scheduled,
        assigned-facility: (some facility)
      })
    ))
  )
)

(define-public (update-repair-progress (item-id uint))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    
    (ok (map-set mel-items
      { item-id: item-id }
      (merge item { status: status-in-repair })
    ))
  )
)

(define-public (close-mel-item (item-id uint))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
      (current-time block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (not (is-eq (get status item) status-closed)) err-already-closed)
    
    (map-set mel-items
      { item-id: item-id }
      (merge item { 
        status: status-closed,
        closed-at: (some current-time)
      })
    )
    
    ;; Update aircraft status
    (update-aircraft-status (get aircraft-registration item))
    
    (ok true)
  )
)

;; Extension Management
(define-public (request-extension (item-id uint) (justification (string-ascii 300)) (new-deadline uint))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
      (extension-id (+ (var-get extension-nonce) u1))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (< (get extension-count item) max-extensions) err-max-extensions)
    (asserts! (not (is-eq (get status item) status-closed)) err-already-closed)
    
    (map-set extensions
      { extension-id: extension-id }
      {
        item-id: item-id,
        requested-by: tx-sender,
        approved-by: none,
        justification: justification,
        old-deadline: (get repair-deadline item),
        new-deadline: new-deadline,
        extension-number: (+ (get extension-count item) u1),
        approved-at: none,
        status: "pending"
      }
    )
    
    (var-set extension-nonce extension-id)
    (ok extension-id)
  )
)

(define-public (approve-extension (extension-id uint))
  (let
    (
      (extension (unwrap! (map-get? extensions { extension-id: extension-id }) err-not-found))
      (item-id (get item-id extension))
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
      (current-time block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    ;; Update extension record
    (map-set extensions
      { extension-id: extension-id }
      (merge extension {
        approved-by: (some tx-sender),
        approved-at: (some current-time),
        status: "approved"
      })
    )
    
    ;; Update MEL item with new deadline
    (map-set mel-items
      { item-id: item-id }
      (merge item {
        repair-deadline: (get new-deadline extension),
        extension-count: (+ (get extension-count item) u1)
      })
    )
    
    (ok true)
  )
)

(define-public (escalate-overdue-item (item-id uint))
  (let
    (
      (item (unwrap! (map-get? mel-items { item-id: item-id }) err-not-found))
      (current-time block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-overdue (get repair-deadline item) current-time) err-overdue)
    
    (ok (map-set mel-items
      { item-id: item-id }
      (merge item { 
        status: status-overdue,
        priority: u1
      })
    ))
  )
)

;; Compliance Functions
(define-public (verify-mel-compliance (aircraft (string-ascii 20)))
  (let
    (
      (status-data (default-to
        { active-items: u0, overdue-items: u0, category-a-count: u0,
          category-b-count: u0, category-c-count: u0, category-d-count: u0,
          flight-eligible: true, last-updated: u0 }
        (map-get? aircraft-mel-status { aircraft: aircraft })
      ))
      (current-time block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    
    ;; Record compliance check
    (map-set compliance-records
      { aircraft: aircraft, check-time: current-time }
      {
        compliant: (and (get flight-eligible status-data) (is-eq (get overdue-items status-data) u0)),
        restrictions: "Standard MEL restrictions apply",
        checked-by: tx-sender,
        active-items-at-check: (get active-items status-data)
      }
    )
    
    (ok (and (get flight-eligible status-data) (is-eq (get overdue-items status-data) u0)))
  )
)

(define-public (check-flight-eligibility (aircraft (string-ascii 20)) (departure (string-ascii 10)) (destination (string-ascii 10)))
  (let
    (
      (status-data (default-to
        { active-items: u0, overdue-items: u0, category-a-count: u0,
          category-b-count: u0, category-c-count: u0, category-d-count: u0,
          flight-eligible: true, last-updated: u0 }
        (map-get? aircraft-mel-status { aircraft: aircraft })
      ))
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    
    ;; Flight eligible if no overdue items
    (ok (is-eq (get overdue-items status-data) u0))
  )
)

;; Helper function to update aircraft status
(define-private (update-aircraft-status (aircraft (string-ascii 20)))
  (let
    (
      (current-status (default-to
        { active-items: u0, overdue-items: u0, category-a-count: u0,
          category-b-count: u0, category-c-count: u0, category-d-count: u0,
          flight-eligible: true, last-updated: u0 }
        (map-get? aircraft-mel-status { aircraft: aircraft })
      ))
    )
    (map-set aircraft-mel-status
      { aircraft: aircraft }
      (merge current-status { last-updated: block-height })
    )
  )
)

;; Read-only Functions
(define-read-only (get-mel-item (item-id uint))
  (map-get? mel-items { item-id: item-id })
)

(define-read-only (get-aircraft-mel-summary (aircraft (string-ascii 20)))
  (map-get? aircraft-mel-status { aircraft: aircraft })
)

(define-read-only (get-extension-details (extension-id uint))
  (map-get? extensions { extension-id: extension-id })
)

(define-read-only (get-compliance-record (aircraft (string-ascii 20)) (check-time uint))
  (map-get? compliance-records { aircraft: aircraft, check-time: check-time })
)

(define-read-only (is-coordinator-authorized (coordinator principal))
  (default-to false (get authorized (map-get? maintenance-coordinators { coordinator: coordinator })))
)

(define-read-only (get-repair-facility (facility-name (string-ascii 100)))
  (map-get? repair-facilities { facility-name: facility-name })
)

(define-read-only (get-total-mel-items)
  (var-get total-mel-items)
)

(define-read-only (get-total-overdue-items)
  (var-get total-overdue-items)
)


;; title: mel-coordinator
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

