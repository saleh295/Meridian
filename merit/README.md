# Meridian

**Meridian** is a non-custodial yield farming protocol built on the Stacks blockchain. Depositors lock STX into permissioned yield vaults and earn block-by-block emissions, with accrued yield claimable at any time. The protocol is governed by a configurable levy mechanism and a single on-chain authority.

---

## How It Works

Meridian introduces the concept of **yield vaults** — isolated yield-bearing pools, each with its own emission rate and asset denomination. A depositor opens a position in a vault by transferring STX to the contract. Rewards accrue per-block against each depositor's share of the vault's total deposits. At any point, a depositor may claim accrued yield, partially or fully withdraw their principal, or perform a force-exit that returns principal immediately while forfeiting unclaimed yield.

A protocol levy (default 3%, adjustable up to 10%) is deducted from each yield disbursement and remitted to the protocol authority.

---

## Contract Overview

### Data Structures

| Map | Key | Purpose |
|-----|-----|---------|
| `yield-vaults` | `vault-id` | Vault configuration and running deposit total |
| `depositor-positions` | `depositor`, `vault-id` | Per-user principal, yield offset, entry block |
| `vault-accumulators` | `vault-id` | Accumulated yield-per-unit and last sync block |

### Public Functions

| Function | Description |
|----------|-------------|
| `deposit` | Lock STX into a vault and open or extend a position |
| `withdraw` | Reduce or close a position; claims pending yield first |
| `claim-yield` | Harvest accrued yield without touching principal |
| `force-exit` | Emergency withdrawal of principal only, yield forfeited |

### Admin Functions (Protocol Authority only)

| Function | Description |
|----------|-------------|
| `provision-vault` | Create a new yield vault |
| `amend-vault-emission` | Update a vault's per-block emission rate |
| `configure-levy-rate` | Adjust the protocol levy (0-10%) |
| `toggle-vault` | Pause or resume a vault |

---

## Yield Calculation

Yield accrues using a **per-unit accumulator** pattern, adapted for integer arithmetic with a 10^6 precision scalar:

```
yield_per_unit += (blocks_elapsed * emission_rate) / deposited_total
accrued_yield   = (principal * yield_per_unit) / 1000000 - yield_offset
```

This approach ensures O(1) reward calculation regardless of how many depositors exist in a vault.

---

## Error Reference

| Constant | Code | Trigger |
|----------|------|---------|
| `ERR_ACCESS_DENIED` | u1000 | Caller is not the protocol authority |
| `ERR_DEFICIT` | u1001 | Withdrawal exceeds deposited principal |
| `ERR_POSITION_EXISTS` | u1002 | Position already open (reserved) |
| `ERR_NO_POSITION` | u1003 | No position found for caller in vault |
| `ERR_MALFORMED_AMOUNT` | u1004 | Zero or out-of-range amount |
| `ERR_VAULT_ABSENT` | u1005 | Vault ID does not exist |
| `ERR_VAULT_COLLISION` | u1006 | Vault ID already in use |

---

## Getting Started

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2+
- Node.js 18+ (for test tooling)

### Install & Test

```bash
git clone https://github.com/saleh295/Meridian.git
cd meridian
clarinet check
clarinet test
```

