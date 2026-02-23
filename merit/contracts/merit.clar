;; Meridian - Yield Farming Protocol on Stacks
;; A decentralized yield farming platform that allows users to deposit STX tokens
;; and earn rewards through a time-based emission mechanism

;; Constants
(define-constant PROTOCOL_AUTHORITY tx-sender)
(define-constant ERR_ACCESS_DENIED (err u1000))
(define-constant ERR_DEFICIT (err u1001))
(define-constant ERR_POSITION_EXISTS (err u1002))
(define-constant ERR_NO_POSITION (err u1003))
(define-constant ERR_MALFORMED_AMOUNT (err u1004))
(define-constant ERR_VAULT_ABSENT (err u1005))
(define-constant ERR_VAULT_COLLISION (err u1006))

;; Data Variables
(define-data-var aggregate-deposits uint u0)
(define-data-var cumulative-disbursements uint u0)
(define-data-var levy-basis-points uint u300) ;; 3% fee (300/10000)

;; Data Maps
(define-map yield-vaults
  { vault-id: uint }
  {
    asset-symbol: (string-ascii 32),
    deposited-total: uint,
    emission-rate: uint,
    last-emission-block: uint,
    operative: bool
  }
)

(define-map depositor-positions
  { depositor: principal, vault-id: uint }
  {
    principal: uint,
    yield-offset: uint,
    last-entry-block: uint
  }
)

(define-map vault-accumulators
  { vault-id: uint }
  {
    yield-per-unit: uint,
    last-sync-block: uint
  }
)

;; Vault counter
(define-data-var vault-sequence uint u1)

;; Read-only functions

(define-read-only (get-aggregate-deposits)
  (var-get aggregate-deposits)
)

(define-read-only (get-depositor-position (depositor principal) (vault-id uint))
  (map-get? depositor-positions { depositor: depositor, vault-id: vault-id })
)

(define-read-only (get-vault-info (vault-id uint))
  (map-get? yield-vaults { vault-id: vault-id })
)

(define-read-only (calculate-accrued-yield (depositor principal) (vault-id uint))
  (let (
    (position (unwrap! (get-depositor-position depositor vault-id) u0))
    (vault (unwrap! (get-vault-info vault-id) u0))
    (accumulator (default-to { yield-per-unit: u0, last-sync-block: u0 }
                              (map-get? vault-accumulators { vault-id: vault-id })))
    (blocks-elapsed (- block-height (get last-sync-block accumulator)))
    (yield-per-unit (+ (get yield-per-unit accumulator)
                       (if (> (get deposited-total vault) u0)
                           (/ (* blocks-elapsed (get emission-rate vault)) (get deposited-total vault))
                           u0)))
    (accrued (if (> (get principal position) u0)
                 (/ (* (get principal position) yield-per-unit) u1000000)
                 u0))
  )
    (- accrued (get yield-offset position))
  )
)

(define-read-only (get-levy-rate)
  (var-get levy-basis-points)
)

;; Private functions

(define-private (sync-vault-accumulator (vault-id uint))
  (let (
    (vault (unwrap! (get-vault-info vault-id) (err u0)))
    (current-accumulator (default-to { yield-per-unit: u0, last-sync-block: u0 }
                                     (map-get? vault-accumulators { vault-id: vault-id })))
    (blocks-elapsed (- block-height (get last-sync-block current-accumulator)))
    (new-yield-per-unit (if (> (get deposited-total vault) u0)
                            (+ (get yield-per-unit current-accumulator)
                               (/ (* blocks-elapsed (get emission-rate vault)) (get deposited-total vault)))
                            (get yield-per-unit current-accumulator)))
  )
    (map-set vault-accumulators
      { vault-id: vault-id }
      {
        yield-per-unit: new-yield-per-unit,
        last-sync-block: block-height
      }
    )
    (ok true)
  )
)

;; Public functions

(define-public (provision-vault (asset-symbol (string-ascii 32)) (emission-rate uint))
  (let (
    (vault-id (var-get vault-sequence))
  )
    (asserts! (is-eq tx-sender PROTOCOL_AUTHORITY) ERR_ACCESS_DENIED)
    (asserts! (is-none (get-vault-info vault-id)) ERR_VAULT_COLLISION)

    (map-set yield-vaults
      { vault-id: vault-id }
      {
        asset-symbol: asset-symbol,
        deposited-total: u0,
        emission-rate: emission-rate,
        last-emission-block: block-height,
        operative: true
      }
    )

    (map-set vault-accumulators
      { vault-id: vault-id }
      {
        yield-per-unit: u0,
        last-sync-block: block-height
      }
    )

    (var-set vault-sequence (+ vault-id u1))
    (ok vault-id)
  )
)

(define-public (deposit (amount uint) (vault-id uint))
  (let (
    (depositor tx-sender)
    (vault (unwrap! (get-vault-info vault-id) ERR_VAULT_ABSENT))
    (current-position (default-to { principal: u0, yield-offset: u0, last-entry-block: u0 }
                                   (get-depositor-position depositor vault-id)))
  )
    (asserts! (> amount u0) ERR_MALFORMED_AMOUNT)
    (asserts! (get operative vault) ERR_VAULT_ABSENT)

    (try! (sync-vault-accumulator vault-id))
    (try! (stx-transfer? amount depositor (as-contract tx-sender)))

    (let (
      (accumulator (unwrap-panic (map-get? vault-accumulators { vault-id: vault-id })))
      (new-principal (+ (get principal current-position) amount))
      (new-yield-offset (/ (* new-principal (get yield-per-unit accumulator)) u1000000))
    )
      (map-set depositor-positions
        { depositor: depositor, vault-id: vault-id }
        {
          principal: new-principal,
          yield-offset: new-yield-offset,
          last-entry-block: block-height
        }
      )

      (map-set yield-vaults
        { vault-id: vault-id }
        (merge vault { deposited-total: (+ (get deposited-total vault) amount) })
      )

      (var-set aggregate-deposits (+ (var-get aggregate-deposits) amount))

      (ok true)
    )
  )
)

(define-public (withdraw (amount uint) (vault-id uint))
  (let (
    (depositor tx-sender)
    (vault (unwrap! (get-vault-info vault-id) ERR_VAULT_ABSENT))
    (position (unwrap! (get-depositor-position depositor vault-id) ERR_NO_POSITION))
  )
    (asserts! (> amount u0) ERR_MALFORMED_AMOUNT)
    (asserts! (>= (get principal position) amount) ERR_DEFICIT)

    (try! (sync-vault-accumulator vault-id))
    (try! (claim-yield vault-id))

    (let (
      (residual-principal (- (get principal position) amount))
      (accumulator (unwrap-panic (map-get? vault-accumulators { vault-id: vault-id })))
      (new-yield-offset (/ (* residual-principal (get yield-per-unit accumulator)) u1000000))
    )
      (if (is-eq residual-principal u0)
          (map-delete depositor-positions { depositor: depositor, vault-id: vault-id })
          (map-set depositor-positions
            { depositor: depositor, vault-id: vault-id }
            {
              principal: residual-principal,
              yield-offset: new-yield-offset,
              last-entry-block: block-height
            }
          )
      )

      (map-set yield-vaults
        { vault-id: vault-id }
        (merge vault { deposited-total: (- (get deposited-total vault) amount) })
      )

      (var-set aggregate-deposits (- (var-get aggregate-deposits) amount))
      (try! (as-contract (stx-transfer? amount tx-sender depositor)))

      (ok true)
    )
  )
)

(define-public (claim-yield (vault-id uint))
  (let (
    (depositor tx-sender)
    (accrued-yield (calculate-accrued-yield depositor vault-id))
    (position (unwrap! (get-depositor-position depositor vault-id) ERR_NO_POSITION))
  )
    (asserts! (> accrued-yield u0) (ok u0))

    (try! (sync-vault-accumulator vault-id))

    (let (
      (levy-amount (/ (* accrued-yield (var-get levy-basis-points)) u10000))
      (net-yield (- accrued-yield levy-amount))
      (accumulator (unwrap-panic (map-get? vault-accumulators { vault-id: vault-id })))
    )
      (map-set depositor-positions
        { depositor: depositor, vault-id: vault-id }
        (merge position
          { yield-offset: (/ (* (get principal position) (get yield-per-unit accumulator)) u1000000) })
      )

      (try! (as-contract (stx-transfer? net-yield tx-sender depositor)))
      (try! (as-contract (stx-transfer? levy-amount tx-sender PROTOCOL_AUTHORITY)))

      (var-set cumulative-disbursements (+ (var-get cumulative-disbursements) accrued-yield))

      (ok net-yield)
    )
  )
)

(define-public (force-exit (vault-id uint))
  (let (
    (depositor tx-sender)
    (position (unwrap! (get-depositor-position depositor vault-id) ERR_NO_POSITION))
    (vault (unwrap! (get-vault-info vault-id) ERR_VAULT_ABSENT))
    (exit-amount (get principal position))
  )
    (map-delete depositor-positions { depositor: depositor, vault-id: vault-id })

    (map-set yield-vaults
      { vault-id: vault-id }
      (merge vault { deposited-total: (- (get deposited-total vault) exit-amount) })
    )

    (var-set aggregate-deposits (- (var-get aggregate-deposits) exit-amount))
    (try! (as-contract (stx-transfer? exit-amount tx-sender depositor)))

    (ok exit-amount)
  )
)

;; Admin functions

(define-public (configure-levy-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender PROTOCOL_AUTHORITY) ERR_ACCESS_DENIED)
    (asserts! (<= new-rate u1000) ERR_MALFORMED_AMOUNT)
    (var-set levy-basis-points new-rate)
    (ok true)
  )
)

(define-public (amend-vault-emission (vault-id uint) (new-rate uint))
  (let (
    (vault (unwrap! (get-vault-info vault-id) ERR_VAULT_ABSENT))
  )
    (asserts! (is-eq tx-sender PROTOCOL_AUTHORITY) ERR_ACCESS_DENIED)
    (try! (sync-vault-accumulator vault-id))

    (map-set yield-vaults
      { vault-id: vault-id }
      (merge vault { emission-rate: new-rate })
    )

    (ok true)
  )
)

(define-public (toggle-vault (vault-id uint))
  (let (
    (vault (unwrap! (get-vault-info vault-id) ERR_VAULT_ABSENT))
  )
    (asserts! (is-eq tx-sender PROTOCOL_AUTHORITY) ERR_ACCESS_DENIED)

    (map-set yield-vaults
      { vault-id: vault-id }
      (merge vault { operative: (not (get operative vault)) })
    )

    (ok true)
  )
)