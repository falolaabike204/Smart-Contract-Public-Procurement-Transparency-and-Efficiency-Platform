;; Contract Compliance Monitoring Contract
;; Ensures government contractors meet all terms and conditions

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u500))
(define-constant ERR-CONTRACT-NOT-FOUND (err u501))
(define-constant ERR-MILESTONE-NOT-FOUND (err u502))
(define-constant ERR-INVALID-STATUS (err u503))
(define-constant ERR-VIOLATION-NOT-FOUND (err u504))
(define-constant ERR-INVALID-INPUT (err u505))

;; Data Variables
(define-data-var next-contract-id uint u1)
(define-data-var next-milestone-id uint u1)
(define-data-var next-violation-id uint u1)

;; Data Maps
(define-map compliance-contracts uint {
    vendor-id: uint,
    contract-title: (string-ascii 200),
    start-date: uint,
    end-date: uint,
    total-value: uint,
    compliance-score: uint,
    status: (string-ascii 20),
    assigned-monitor: principal,
    created-at: uint,
    last-reviewed: uint
})

(define-map milestones uint {
    contract-id: uint,
    milestone-name: (string-ascii 100),
    due-date: uint,
    completion-date: (optional uint),
    status: (string-ascii 20),
    compliance-rating: uint,
    deliverable-hash: (optional (buff 32)),
    reviewer: (optional principal)
})

(define-map violations uint {
    contract-id: uint,
    violation-type: (string-ascii 50),
    description: (string-ascii 500),
    severity: (string-ascii 20), ;; low, medium, high, critical
    penalty-amount: uint,
    reported-date: uint,
    resolution-date: (optional uint),
    status: (string-ascii 20),
    reported-by: principal
})

(define-map compliance-officers principal bool)
(define-map penalty-rates (string-ascii 20) uint) ;; severity -> penalty percentage

;; Authorization Functions
(define-public (add-compliance-officer (officer principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (ok (map-set compliance-officers officer true))
    )
)

;; Contract Management
(define-public (create-compliance-contract
    (vendor-id uint)
    (contract-title (string-ascii 200))
    (start-date uint)
    (end-date uint)
    (total-value uint))
    (let ((contract-id (var-get next-contract-id)))
        (asserts! (default-to false (map-get? compliance-officers tx-sender)) ERR-NOT-AUTHORIZED)
        (asserts! (and (> (len contract-title) u0) (> end-date start-date) (> total-value u0)) ERR-INVALID-INPUT)

        (map-set compliance-contracts contract-id {
            vendor-id: vendor-id,
            contract-title: contract-title,
            start-date: start-date,
            end-date: end-date,
            total-value: total-value,
            compliance-score: u100,
            status: "active",
            assigned-monitor: tx-sender,
            created-at: block-height,
            last-reviewed: block-height
        })

        (var-set next-contract-id (+ contract-id u1))
        (ok contract-id)
    )
)

;; Milestone Management
(define-public (add-milestone (contract-id uint) (milestone-name (string-ascii 100)) (due-date uint))
    (let ((milestone-id (var-get next-milestone-id))
          (contract-data (unwrap! (map-get? compliance-contracts contract-id) ERR-CONTRACT-NOT-FOUND)))

        (asserts! (default-to false (map-get? compliance-officers tx-sender)) ERR-NOT-AUTHORIZED)
        (asserts! (and (> (len milestone-name) u0) (> due-date block-height)) ERR-INVALID-INPUT)

        (map-set milestones milestone-id {
            contract-id: contract-id,
            milestone-name: milestone-name,
            due-date: due-date,
            completion-date: none,
            status: "pending",
            compliance-rating: u0,
            deliverable-hash: none,
            reviewer: none
        })

        (var-set next-milestone-id (+ milestone-id u1))
        (ok milestone-id)
    )
)

(define-public (complete-milestone (milestone-id uint) (deliverable-hash (buff 32)) (compliance-rating uint))
    (let ((milestone-data (unwrap! (map-get? milestones milestone-id) ERR-MILESTONE-NOT-FOUND)))
        (asserts! (default-to false (map-get? compliance-officers tx-sender)) ERR-NOT-AUTHORIZED)
        (asserts! (<= compliance-rating u100) ERR-INVALID-INPUT)

        (map-set milestones milestone-id (merge milestone-data {
            completion-date: (some block-height),
            status: "completed",
            compliance-rating: compliance-rating,
            deliverable-hash: (some deliverable-hash),
            reviewer: (some tx-sender)
        }))

        ;; Update contract compliance score
        (update-contract-compliance-score (get contract-id milestone-data))
    )
)

;; Violation Management
(define-public (report-violation
    (contract-id uint)
    (violation-type (string-ascii 50))
    (description (string-ascii 500))
    (severity (string-ascii 20)))
    (let ((violation-id (var-get next-violation-id))
          (contract-data (unwrap! (map-get? compliance-contracts contract-id) ERR-CONTRACT-NOT-FOUND))
          (penalty-rate (default-to u5 (map-get? penalty-rates severity)))
          (penalty-amount (/ (* (get total-value contract-data) penalty-rate) u100)))

        (asserts! (default-to false (map-get? compliance-officers tx-sender)) ERR-NOT-AUTHORIZED)
        (asserts! (> (len description) u0) ERR-INVALID-INPUT)

        (map-set violations violation-id {
            contract-id: contract-id,
            violation-type: violation-type,
            description: description,
            severity: severity,
            penalty-amount: penalty-amount,
            reported-date: block-height,
            resolution-date: none,
            status: "open",
            reported-by: tx-sender
        })

        ;; Update contract compliance score
        (let ((score-reduction (if (is-eq severity "critical") u20
                               (if (is-eq severity "high") u15
                               (if (is-eq severity "medium") u10 u5))))
              (new-score (if (>= (get compliance-score contract-data) score-reduction)
                           (- (get compliance-score contract-data) score-reduction)
                           u0)))
            (map-set compliance-contracts contract-id (merge contract-data {
                compliance-score: new-score,
                last-reviewed: block-height
            }))
        )

        (var-set next-violation-id (+ violation-id u1))
        (ok violation-id)
    )
)

(define-public (resolve-violation (violation-id uint) (resolution-notes (string-ascii 500)))
    (let ((violation-data (unwrap! (map-get? violations violation-id) ERR-VIOLATION-NOT-FOUND)))
        (asserts! (default-to false (map-get? compliance-officers tx-sender)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status violation-data) "open") ERR-INVALID-STATUS)

        (map-set violations violation-id (merge violation-data {
            resolution-date: (some block-height),
            status: "resolved"
        }))

        (ok true)
    )
)

;; Penalty Management
(define-public (set-penalty-rate (severity (string-ascii 20)) (rate uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (<= rate u50) ERR-INVALID-INPUT) ;; Max 50% penalty
        (ok (map-set penalty-rates severity rate))
    )
)

;; Helper Functions
(define-private (update-contract-compliance-score (contract-id uint))
    (let ((contract-data (unwrap! (map-get? compliance-contracts contract-id) ERR-CONTRACT-NOT-FOUND)))
        ;; This is a simplified calculation - in practice, you'd aggregate all milestone ratings
        (ok true)
    )
)

;; Automated Compliance Checks
(define-public (run-compliance-check (contract-id uint))
    (let ((contract-data (unwrap! (map-get? compliance-contracts contract-id) ERR-CONTRACT-NOT-FOUND)))
        (asserts! (default-to false (map-get? compliance-officers tx-sender)) ERR-NOT-AUTHORIZED)

        ;; Check for overdue milestones
        (let ((overdue-penalty (if (> block-height (get end-date contract-data)) u10 u0))
              (current-score (get compliance-score contract-data))
              (new-score (if (>= current-score overdue-penalty)
                          (- current-score overdue-penalty)
                          u0)))

            (map-set compliance-contracts contract-id (merge contract-data {
                compliance-score: new-score,
                last-reviewed: block-height,
                status: (if (< new-score u50) "non-compliant" "active")
            }))

            (ok new-score)
        )
    )
)

;; Reporting Functions
(define-read-only (get-compliance-report (contract-id uint))
    (match (map-get? compliance-contracts contract-id)
        contract-data (ok {
            compliance-score: (get compliance-score contract-data),
            status: (get status contract-data),
            total-value: (get total-value contract-data),
            days-remaining: (if (> (get end-date contract-data) block-height)
                             (- (get end-date contract-data) block-height)
                             u0),
            last-reviewed: (get last-reviewed contract-data)
        })
        ERR-CONTRACT-NOT-FOUND
    )
)

(define-read-only (get-violation-summary (contract-id uint))
    ;; This would aggregate all violations for a contract
    ;; Simplified implementation
    (ok {
        total-violations: u0, ;; Would count actual violations
        total-penalties: u0,  ;; Would sum actual penalties
        critical-violations: u0,
        resolved-violations: u0
    })
)

;; Query Functions
(define-read-only (get-compliance-contract (contract-id uint))
    (map-get? compliance-contracts contract-id)
)

(define-read-only (get-milestone (milestone-id uint))
    (map-get? milestones milestone-id)
)

(define-read-only (get-violation (violation-id uint))
    (map-get? violations violation-id)
)

(define-read-only (is-compliance-officer (user principal))
    (default-to false (map-get? compliance-officers user))
)

(define-read-only (get-penalty-rate (severity (string-ascii 20)))
    (default-to u5 (map-get? penalty-rates severity))
)
