;; Digital Identity Manager Contract
;; Manages self-sovereign identity credentials with selective disclosure

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-credential-not-found (err u101))
(define-constant err-credential-exists (err u102))
(define-constant err-invalid-issuer (err u103))
(define-constant err-credential-revoked (err u104))
(define-constant err-invalid-disclosure (err u105))
(define-constant err-verification-failed (err u106))

;; Data structures
(define-map identities
  principal
  {
    created-at: uint,
    updated-at: uint,
    active: bool
  }
)

(define-map credentials
  { owner: principal, credential-id: uint }
  {
    issuer: principal,
    credential-type: (string-ascii 50),
    credential-hash: (buff 32),
    issued-at: uint,
    expires-at: uint,
    revoked: bool,
    metadata: (string-utf8 256)
  }
)

(define-map credential-counter principal uint)

(define-map authorized-verifiers
  { owner: principal, verifier: principal }
  {
    credential-id: uint,
    authorized-at: uint,
    expires-at: uint,
    disclosure-level: (string-ascii 20)
  }
)

(define-map trusted-issuers
  principal
  {
    name: (string-utf8 100),
    registered-at: uint,
    active: bool
  }
)

(define-map verification-logs
  { credential-id: uint, verifier: principal, timestamp: uint }
  {
    owner: principal,
    result: bool,
    disclosure-level: (string-ascii 20)
  }
)

(define-data-var verification-counter uint u0)

;; Private functions
(define-private (is-identity-owner (owner principal))
  (is-eq tx-sender owner)
)

(define-private (get-next-credential-id (owner principal))
  (let
    ((current-count (default-to u0 (map-get? credential-counter owner))))
    (begin
      (map-set credential-counter owner (+ current-count u1))
      current-count
    )
  )
)

;; Public functions

;; Initialize identity
(define-public (create-identity)
  (let
    ((existing-identity (map-get? identities tx-sender)))
    (if (is-some existing-identity)
      (err err-credential-exists)
      (begin
        (map-set identities tx-sender {
          created-at: block-height,
          updated-at: block-height,
          active: true
        })
        (ok true)
      )
    )
  )
)

;; Register as trusted issuer
(define-public (register-issuer (name (string-utf8 100)))
  (begin
    (map-set trusted-issuers tx-sender {
      name: name,
      registered-at: block-height,
      active: true
    })
    (ok true)
  )
)

;; Issue credential to an identity
(define-public (issue-credential
  (owner principal)
  (credential-type (string-ascii 50))
  (credential-hash (buff 32))
  (expires-at uint)
  (metadata (string-utf8 256)))
  (let
    (
      (issuer-info (map-get? trusted-issuers tx-sender))
      (credential-id (get-next-credential-id owner))
    )
    (if (is-none issuer-info)
      err-invalid-issuer
      (begin
        (map-set credentials
          { owner: owner, credential-id: credential-id }
          {
            issuer: tx-sender,
            credential-type: credential-type,
            credential-hash: credential-hash,
            issued-at: block-height,
            expires-at: expires-at,
            revoked: false,
            metadata: metadata
          }
        )
        (ok credential-id)
      )
    )
  )
)

;; Revoke a credential (only issuer)
(define-public (revoke-credential (owner principal) (credential-id uint))
  (let
    (
      (credential (unwrap! (map-get? credentials { owner: owner, credential-id: credential-id })
        err-credential-not-found))
    )
    (if (is-eq tx-sender (get issuer credential))
      (begin
        (map-set credentials
          { owner: owner, credential-id: credential-id }
          (merge credential { revoked: true })
        )
        (ok true)
      )
      err-not-authorized
    )
  )
)

;; Authorize a verifier for selective disclosure
(define-public (authorize-verifier
  (verifier principal)
  (credential-id uint)
  (expires-at uint)
  (disclosure-level (string-ascii 20)))
  (let
    (
      (credential (unwrap! (map-get? credentials { owner: tx-sender, credential-id: credential-id })
        err-credential-not-found))
    )
    (if (get revoked credential)
      err-credential-revoked
      (begin
        (map-set authorized-verifiers
          { owner: tx-sender, verifier: verifier }
          {
            credential-id: credential-id,
            authorized-at: block-height,
            expires-at: expires-at,
            disclosure-level: disclosure-level
          }
        )
        (ok true)
      )
    )
  )
)

;; Verify credential (by authorized verifier)
(define-public (verify-credential
  (owner principal)
  (credential-id uint)
  (provided-hash (buff 32)))
  (let
    (
      (credential (unwrap! (map-get? credentials { owner: owner, credential-id: credential-id })
        err-credential-not-found))
      (authorization (map-get? authorized-verifiers { owner: owner, verifier: tx-sender }))
    )
    (if (is-none authorization)
      err-not-authorized
      (if (get revoked credential)
        err-credential-revoked
        (let
          (
            (is-valid (is-eq (get credential-hash credential) provided-hash))
            (is-expired (> block-height (get expires-at credential)))
          )
          (begin
            (map-set verification-logs
              { credential-id: credential-id, verifier: tx-sender, timestamp: block-height }
              {
                owner: owner,
                result: (and is-valid (not is-expired)),
                disclosure-level: (get disclosure-level (unwrap-panic authorization))
              }
            )
            (ok (and is-valid (not is-expired)))
          )
        )
      )
    )
  )
)

;; Revoke verifier authorization
(define-public (revoke-authorization (verifier principal))
  (let
    (
      (authorization (map-get? authorized-verifiers { owner: tx-sender, verifier: verifier }))
    )
    (if (is-some authorization)
      (begin
        (map-delete authorized-verifiers { owner: tx-sender, verifier: verifier })
        (ok true)
      )
      err-not-authorized
    )
  )
)

;; Update identity status
(define-public (update-identity-status (active bool))
  (let
    (
      (identity (unwrap! (map-get? identities tx-sender) err-credential-not-found))
    )
    (begin
      (map-set identities tx-sender
        (merge identity { updated-at: block-height, active: active })
      )
      (ok true)
    )
  )
)

;; Read-only functions

(define-read-only (get-identity (owner principal))
  (ok (map-get? identities owner))
)

(define-read-only (get-credential (owner principal) (credential-id uint))
  (ok (map-get? credentials { owner: owner, credential-id: credential-id }))
)

(define-read-only (get-credential-count (owner principal))
  (ok (default-to u0 (map-get? credential-counter owner)))
)

(define-read-only (is-trusted-issuer (issuer principal))
  (ok (is-some (map-get? trusted-issuers issuer)))
)

(define-read-only (get-issuer-info (issuer principal))
  (ok (map-get? trusted-issuers issuer))
)

(define-read-only (is-authorized-verifier (owner principal) (verifier principal))
  (ok (is-some (map-get? authorized-verifiers { owner: owner, verifier: verifier })))
)

(define-read-only (get-authorization (owner principal) (verifier principal))
  (ok (map-get? authorized-verifiers { owner: owner, verifier: verifier }))
)

(define-read-only (is-credential-valid (owner principal) (credential-id uint))
  (match (map-get? credentials { owner: owner, credential-id: credential-id })
    credential
      (ok (and
        (not (get revoked credential))
        (<= block-height (get expires-at credential))
      ))
    (ok false)
  )
)

(define-read-only (get-verification-log
  (credential-id uint)
  (verifier principal)
  (timestamp uint))
  (ok (map-get? verification-logs
    { credential-id: credential-id, verifier: verifier, timestamp: timestamp }))
)


;; title: identity-manager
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

