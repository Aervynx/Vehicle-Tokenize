# Aervynx Commercial Vehicle Fleets — RWA Protocol

[![Solidity](https://img.shields.io/badge/Solidity-%5E0.8.20-363636?logo=solidity)](https://soliditylang.org/)
[![OpenZeppelin](https://img.shields.io/badge/OpenZeppelin-Upgradeable%20v5-4E5EE4?logo=openzeppelin)](https://docs.openzeppelin.com/contracts/5.x/)
[![Foundry](https://img.shields.io/badge/Built%20with-Foundry-FFDB1C)](https://getfoundry.sh/)
[![Network](https://img.shields.io/badge/Network-DotOne%20Chain%20(ID%3A%20505)-00D1FF)](#8-deployment--upgrade-guide-dotone-chain-505)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

An institutional-grade, modular **Real-World Asset (RWA)** smart contract suite for tokenizing commercial vehicle fleets under Special Purpose Vehicle (SPV) structures on **DotOne Chain (Chain ID: 505)** within the **Aervynx** ecosystem.

The protocol enforces KYC-compliant fractional ownership, automates periodic revenue waterfalls with `1e27` yield precision, safeguards maintenance reserves via multi-sig + 24-hour timelocks, validates off-chain operational reports with EIP-712 multi-oracle consensus, anchors governance to `ERC20Votes` snapshots, and maintains an immutable on-chain tax and depreciation ledger.

---

## Table of Contents

1. [System Architecture](#1-system-architecture)
2. [Core & Peripheral Modules](#2-core--peripheral-modules)
3. [Financial Waterfall & Yield Accounting](#3-financial-waterfall--yield-accounting)
4. [Security Controls & Protocol Invariants](#4-security-controls--protocol-invariants)
5. [Role-Based Access Control (RBAC) Matrix](#5-role-based-access-control-rbac-matrix)
6. [Repository Structure](#6-repository-structure)
7. [Quick Start (Build & Test)](#7-quick-start-build--test)
8. [Deployment & Upgrade Guide (DotOne Chain 505)](#8-deployment--upgrade-guide-dotone-chain-505)
9. [Off-Chain Integration (ABI Export & EIP-712 Signing)](#9-off-chain-integration-abi-export--eip-712-signing)
10. [Static Analysis & CI/CD](#10-static-analysis--cicd)
11. [Author & License](#11-author--license)

---

## 1. System Architecture

All 7 protocol contracts follow the **UUPS (EIP-1822 / ERC-1967)** upgradeable proxy pattern with dedicated storage gaps (`__gap`), custom errors for gas efficiency, and role-gated administrative controls.

```mermaid
flowchart TB
    subgraph OffChain["Off-Chain Infrastructure"]
        IoT["IoT / OBD-II Telematics Feeder"]
        Oracles["Multi-Oracle Signers (EIP-712)"]
        SPV["SPV / Settlement Agent"]
        Accountant["Certified Accountant"]
    end

    subgraph Core["Core Financial & Ownership Layer (UUPS Proxies)"]
        Registry["VehicleRWARegistry\n(ERC20 + ERC20Votes + Whitelist)"]
        Pool["VehicleProfitPool\n(Financial Waterfall + 1e27 Yield)"]
        Vault["MaintenanceAndInsuranceVault\n(Monthly Cap + Multi-Sig + 24h Timelock)"]
    end

    subgraph Modules["Verification, Governance & Compliance Layer (UUPS Proxies)"]
        Telematics["TelematicsOracleSync\n(Odometer Guard + Dynamic Reserve Floor)"]
        Verifier["VehicleReportVerifier\n(EIP-712 Quorum Settlement)"]
        Gov["EmergencyGovernanceHook\n(Snapshot Voting + Approved Targets)"]
        Tax["AutomatedTaxAndAuditLedger\n(Append-Only Tax & Depreciation)"]
    end

    IoT -- "syncTelemetry()" --> Telematics
    Oracles -- "EIP-712 Signatures" --> Verifier
    SPV -- "Gross Revenue (USDT)" --> Verifier
    Verifier -- "Check Reserve Floor" --> Telematics
    Verifier -- "finalizePeriod()" --> Pool

    Registry -- "_update() -> updateEarnings()" --> Pool
    Pool -- "Reserve Allocation" --> Vault
    Pool -- "OPEX + Operator Share" --> OpWallet["Operator Wallet"]
    Pool -- "claimReward()" --> Investors["Whitelisted Investors"]

    Registry -- "getPastVotes() / getPastTotalSupply()" --> Gov
    Gov -- "Emergency Pause / Parameter Override" --> Core
    Accountant -- "recordPeriodEntry() / recordAdjustment()" --> Tax
```

---

## 2. Core & Peripheral Modules

| # | Contract | Path | Upgradeable | Primary Responsibility |
| :-: | :--- | :--- | :-: | :--- |
| 1 | **`VehicleRWARegistry`** | `src/VehicleRWARegistry.sol` | UUPS | SPV fleet registration, ERC-20 ownership units, KYC transfer whitelisting, `ERC20Votes` governance checkpoints, and automatic profit-pool reward checkpointing on every transfer. |
| 2 | **`VehicleProfitPool`** | `src/VehicleProfitPool.sol` | UUPS | Executes periodic financial waterfalls (OPEX, reserve, operator share, investor yield) using `1e27` precision (`PRECISION`) to eliminate rounding loss across 6-decimal stablecoins. |
| 3 | **`MaintenanceAndInsuranceVault`** | `src/MaintenanceAndInsuranceVault.sol` | UUPS | Escrow custody for fleet maintenance and insurance reserves with a rolling 30-day withdrawal cap, multi-sig approval for high-value claims, 24-hour timelock queue, and admin emergency veto. |
| 4 | **`VehicleReportVerifier`** | `src/VehicleReportVerifier.sol` | UUPS | Verifies off-chain financial period reports signed by `M-of-N` oracles using EIP-712, enforces the on-chain telematics reserve floor, and atomically triggers `finalizePeriod()`. |
| 5 | **`TelematicsOracleSync`** | `src/TelematicsOracleSync.sol` | UUPS | Stores monotonic odometer mileage, engine hours, fuel efficiency, and health index (`0–100`); dynamically computes minimum maintenance reserve ratios (`10% / 15% / 25%`). |
| 6 | **`EmergencyGovernanceHook`** | `src/EmergencyGovernanceHook.sol` | UUPS | Fast-track token-holder governance anchored to `block.number - 1` snapshots for total-loss settlement, operator replacement, and emergency protocol pauses on whitelisted target contracts. |
| 7 | **`AutomatedTaxAndAuditLedger`** | `src/AutomatedTaxAndAuditLedger.sol` | UUPS | Append-only regulatory ledger calculating taxable income, estimated corporate tax, accumulated per-asset depreciation, and signed audit adjustments without mutating historical records. |

---

## 3. Financial Waterfall & Yield Accounting

### Periodic Settlement Flow

When `VehicleReportVerifier.submitAndSettleReport()` validates a multi-oracle `PeriodReport`, it checks the telematics reserve floor and invokes `VehicleProfitPool.finalizePeriod()`:

1. **Telematics Reserve Floor Validation (Optional On-Chain Guard):**

   | Fleet Health Index | Risk Tier | Default Minimum Reserve (`BPS`) | Maintenance Alert |
   | :---: | :--- | :---: | :---: |
   | `80 – 100` | Healthy (`baseReserveBps`) | `1000` (10%) | Cleared |
   | `60 – 79` | Elevated (`elevatedReserveBps`) | `1500` (15%) | Cleared |
   | `0 – 59` | Critical (`criticalReserveBps`) | `2500` (25%) | Triggered |

   $$\text{MinReserve} = \left\lfloor \frac{\text{GrossRevenue} \times \text{RecommendedReserveBps}}{10{,}000} \right\rfloor$$

2. **Net Profit & Split Calculation:**
   $$\text{NetProfit} = \text{GrossRevenue} - \text{OPEX} - \text{Reserve}$$
   $$\text{InvestorPool} = \left\lfloor \frac{\text{NetProfit} \times \text{investorShareBps}}{10{,}000} \right\rfloor \quad (\text{default } \text{investorShareBps} = 5000 = 50\%)$$
   $$\text{OperatorShare} = \text{NetProfit} - \text{InvestorPool}$$

3. **Pro-Rata Yield Accumulator (`1e27` Precision):**
   $$\Delta \text{rewardPerShare} = \left\lfloor \frac{\text{InvestorPool} \times 10^{27}}{\text{totalSupply}} \right\rfloor$$
   $$\text{earned}(u) = \text{rewards}[u] + \left\lfloor \frac{\text{balanceOf}(u) \times (\text{rewardPerShare} - \text{userRewardPerSharePaid}[u])}{10^{27}} \right\rfloor$$

### Worked Example (6-Decimal USDT)

Assume `1,000 ACFV` total supply (Investor A holds `40%`, Investor B holds `10%`, SPV holds `50%`) and a vehicle with `healthIndex = 75` (15% minimum reserve):

| Line Item | Formula / Rule | Amount (USDT) | Destination |
| :--- | :--- | ---: | :--- |
| **Gross Revenue** | Period settlement inflow | `100,000.00` | Pulled via `VehicleReportVerifier` |
| **OPEX Deduction** | Fuel, driver & routine ops | `-10,000.00` | `operatorWallet` |
| **Maintenance Reserve** | Meets 15% telematics floor | `-15,000.00` | `MaintenanceAndInsuranceVault` |
| **Net Profit** | `100,000 - 10,000 - 15,000` | `75,000.00` | Split 50 / 50 |
| **Operator Profit Share** | 50% of Net Profit | `37,500.00` | `operatorWallet` (Total: `47,500`) |
| **Investor Yield Pool** | 50% of Net Profit | `37,500.00` | `VehicleProfitPool` (`A: 15,000`, `B: 3,750`, `SPV: 18,750`) |

---

## 4. Security Controls & Protocol Invariants

* **Transfer Reward Sync Hook:** `VehicleRWARegistry._update()` calls `profitPool.updateEarnings(from)` and `profitPool.updateEarnings(to)` **before** mutating balances. Secondary transfers never lose accrued rewards or leak historical yield to new buyers.
* **Anti-Double-Voting Snapshots:** `EmergencyGovernanceHook` evaluates voting weight exclusively via `getPastVotes(voter, snapshotBlock)` and `getPastTotalSupply(snapshotBlock)` anchored to `block.number - 1`. Transferring tokens mid-vote cannot inflate voting power.
* **Defense-in-Depth Escrow Custody (`MaintenanceAndInsuranceVault`):**
  * **Rolling Monthly Cap:** `currentPeriodSpent` automatically resets every `30 days` and blocks payouts exceeding `monthlyWithdrawalCap`.
  * **Tiered Multi-Sig Approvals:** Claims below `highValueThreshold` execute with 1 auditor; claims at or above `highValueThreshold` require `requiredHighValueApprovals` (`>= 2`) distinct auditors.
  * **24-Hour Execution Timelock & Emergency Veto:** Approved high-value claims enter `QUEUED` state for `24 hours` (`MAX_TIMELOCK_DELAY = 7 days`), during which `DEFAULT_ADMIN_ROLE` can invoke `cancelQueuedClaim()`.
* **EIP-712 Signature Hardening (`VehicleReportVerifier`):** Enforces low-`s` values (`<= SECP256K1N_HALF`) against signature malleability, deduplicates oracle signers per batch, validates `deadline`, and increments a sequential `currentNonce` against replay attacks.
* **Monotonic IoT Guards (`TelematicsOracleSync`):** Reverts on any odometer (`OdometerRollbackDetected`) or engine-hour (`EngineHoursRollbackDetected`) decrease.
* **Compliance Gating:** Secondary peer-to-peer transfers of RWA tokens revert (`AccountNotWhitelisted`) unless both sender and recipient pass KYC whitelisting.
* **Upgrade & Reentrancy Safety:** All state-mutating token flows follow Checks-Effects-Interactions with custom reentrancy guards, `_disableInitializers()` in implementation constructors, and reserved `__gap` slots for future UUPS upgrades.

---

## 5. Role-Based Access Control (RBAC) Matrix

| Contract | Role | Recommended Production Holder | Authorized Capabilities |
| :--- | :--- | :--- | :--- |
| **All 7 Contracts** | `DEFAULT_ADMIN_ROLE` | Multi-Sig Safe (`MULTISIG_ADMIN`) | Grant/revoke roles, pause/unpause, update policy parameters, emergency veto on queued vault claims. |
| **All 7 Contracts** | `UPGRADER_ROLE` | Multi-Sig Safe + Timelock | Authorize UUPS implementation upgrades via `_authorizeUpgrade()`. |
| **`VehicleRWARegistry`** | `OPERATOR_ROLE` | SPV Operations Wallet | `registerVehicle()`, `setVehicleActive()`. |
| **`VehicleRWARegistry`** | `COMPLIANCE_ROLE` | KYC / Compliance Service | `setWhitelist()` for investor onboarding and freeze/unfreeze. |
| **`VehicleProfitPool`** | `AUDITOR_ROLE` | `VehicleReportVerifier` Proxy | `finalizePeriod()` following multi-oracle EIP-712 verification. |
| **`MaintenanceAndInsuranceVault`** | `FLEET_MANAGER_ROLE` | Fleet Operator Wallet | `submitClaim()` with invoice hashes for repair/insurance payouts. |
| **`MaintenanceAndInsuranceVault`** | `AUDITOR_ROLE` | Independent Auditors (2+) | `approveClaim()`, `executeQueuedClaim()`, `rejectClaim()`. |
| **`VehicleReportVerifier`** | `ORACLE_SIGNER_ROLE` | Independent Oracle Nodes (2+) | Off-chain EIP-712 signing of `PeriodReport` payloads. |
| **`TelematicsOracleSync`** | `ORACLE_FEEDER_ROLE` | IoT / OBD-II Bridge Service | `syncTelemetry()` for mileage, engine hours, and health index updates. |
| **`EmergencyGovernanceHook`** | `GUARDIAN_ROLE` | Multi-Sig Safe / Security Council | Create emergency proposals without minimum token weight; `cancelProposal()`. |
| **`AutomatedTaxAndAuditLedger`** | `ACCOUNTANT_ROLE` | SPV Accounting / Audit Service | `recordPeriodEntry()`, `recordAdjustment()`. |

> **Governance Execution Hook:** During deployment, `EmergencyGovernanceHook` is granted `DEFAULT_ADMIN_ROLE` on `VehicleRWARegistry`, `VehicleProfitPool`, and `MaintenanceAndInsuranceVault`, and those three proxies are registered via `setApprovedTarget()`.

---

## 6. Repository Structure

```text
Commercial-Vehicle-Fleets/
├── .github/
│   └── workflows/
│       └── ci.yml                        # Foundry fmt, build --sizes, test & Slither CI
├── abi/                                  # Auto-generated JSON ABIs & TypeScript exports
├── deployments/                          # Chain-indexed deployment manifests (JSON)
├── script/
│   ├── DeployVehicleRWA.s.sol            # Full 7-proxy UUPS deployment & role wiring
│   └── UpgradeVehicleRWA.s.sol           # Controlled UUPS upgradeToAndCall script
├── scripts/
│   ├── export-abi.mjs                    # Extracts clean ABIs & abi/index.ts from out/
│   └── sign-period-report.ts             # Ethers v6 EIP-712 multi-oracle signer helper
├── src/
│   ├── VehicleRWARegistry.sol
│   ├── VehicleProfitPool.sol
│   ├── MaintenanceAndInsuranceVault.sol
│   ├── VehicleReportVerifier.sol
│   ├── TelematicsOracleSync.sol
│   ├── EmergencyGovernanceHook.sol
│   └── AutomatedTaxAndAuditLedger.sol
├── test/
│   ├── mocks/
│   │   └── MockUSDT.sol                  # 6-decimal USDT mock
│   ├── CoreFleetFinance.t.sol            # Remix modular tests (Registry, Pool, Vault)
│   ├── FleetModules.t.sol                # Remix modular tests (IoT, Verifier, Gov, Tax)
│   ├── VehicleRWAIntegration.t.sol       # Foundry end-to-end 7-contract lifecycle tests
│   └── VehicleRWAFuzz.t.sol              # Foundry fuzz invariants (solvency, cap, tax)
├── .env.example                          # Environment variables template
├── foundry.toml                          # Compiler, optimizer, via_ir & fs_permissions
├── remappings.txt                        # OpenZeppelin v5 & forge-std remappings
└── slither.config.json                   # Slither static analysis configuration
```

---

## 7. Quick Start (Build & Test)

### Prerequisites

* [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`, `anvil`)
* Node.js `v20+` (for ABI export and EIP-712 signing scripts)

### Installation & Compilation

```bash
git clone [https://github.com/ParsaAbolhasani/Commercial-Vehicle-Fleets.git](https://github.com/ParsaAbolhasani/Commercial-Vehicle-Fleets.git)
cd Commercial-Vehicle-Fleets

# Install OpenZeppelin v5 & Forge standard libraries
forge install OpenZeppelin/openzeppelin-contracts@v5.0.0 --no-commit
forge install OpenZeppelin/openzeppelin-contracts-upgradeable@v5.0.0 --no-commit

# Compile all contracts and inspect EIP-170 bytecode sizes
forge build --sizes
```

### Running the Test Suite

```bash
# Run full Foundry integration, unit, and fuzz test suites
forge test -vvv

# Inspect function-level gas benchmarks
forge test --gas-report

# Generate line & branch coverage report
forge coverage
```

> **Remix IDE Note:** If compiling or running `test/CoreFleetFinance.t.sol` and `test/FleetModules.t.sol` inside Remix IDE, enable **Optimization (`runs = 200`)** under *Solidity Compiler -> Advanced Configurations* to keep bytecode well below the 24,576-byte EIP-170 ceiling.

---

## 8. Deployment & Upgrade Guide (DotOne Chain 505)

### Step 1: Configure Environment Variables

Copy `.env.example` to `.env` and populate all network, token, and signer addresses (ensure `.env` is listed in `.gitignore`):

```bash
cp .env.example .env
mkdir -p deployments
```

Key parameters in `.env`:

| Variable | Description | Example / Default |
| :--- | :--- | :--- |
| `RPC_URL` | DotOne Chain JSON-RPC endpoint | `https://rpc.dotone.network` |
| `CHAIN_ID` | Target EVM Chain ID | `505` |
| `PRIVATE_KEY` | Deployer private key (funded with native gas token) | `0x...` |
| `PAYMENT_TOKEN` | 6-decimal settlement stablecoin (e.g., USDT) | `0x...` |
| `MONTHLY_WITHDRAWAL_CAP` | Vault 30-day cap (atomic units) | `10000000000` (10,000 USDT) |
| `HIGH_VALUE_THRESHOLD` | Multi-sig + 24h timelock threshold | `3000000000` (3,000 USDT) |
| `REQUIRED_HIGH_VALUE_APPROVALS` | Minimum auditor approvals (`>= 2`) | `2` |
| `ORACLE_SIGNATURE_THRESHOLD` | Minimum EIP-712 oracle signatures | `2` |
| `TAX_RATE_BPS` | Corporate tax rate in basis points | `2500` (25%) |
| `MULTISIG_ADMIN` | Production Safe address for admin/upgrader handoff | `0x...` (or `0x0` on testnet) |
| `RENOUNCE_DEPLOYER_ADMIN` | Set `true` in production to revoke deployer admin rights | `false` / `true` |

Ensure `foundry.toml` includes write permission for deployment artifacts:

```toml
fs_permissions = [{ access = "read-write", path = "./deployments" }]
```

### Step 2: Dry-Run Simulation & Live Broadcast

```bash
source .env

# 1. Simulate full 7-proxy deployment and role wiring without broadcasting
forge script script/DeployVehicleRWA.s.sol:DeployVehicleRWA \
  --rpc-url $RPC_URL \
  -vvvv

# 2. Broadcast live deployment transactions to DotOne Chain (ID: 505)
forge script script/DeployVehicleRWA.s.sol:DeployVehicleRWA \
  --rpc-url $RPC_URL \
  --broadcast \
  --legacy \
  -vvvv
```

*(Remove `--legacy` if your target RPC supports EIP-1559 dynamic fee transactions.)*

Upon completion, all 14 addresses (7 UUPS proxies + 7 implementation contracts) are automatically exported to:
`deployments/vehicle-rwa-505.json`

### Step 3: Post-Deployment Verification Checklist

1. Verify `VehicleRWARegistry.profitPool()` equals `profitPoolProxy`.
2. Verify `VehicleReportVerifier.telematicsOracle()` equals `telematicsProxy`.
3. Confirm `VehicleProfitPool.hasRole(AUDITOR_ROLE, verifierProxy)` is `true`.
4. Confirm `EmergencyGovernanceHook.approvedTargets(proxy)` is `true` for Registry, ProfitPool, and Vault.
5. On mainnet, confirm `MULTISIG_ADMIN` holds `DEFAULT_ADMIN_ROLE` and `UPGRADER_ROLE` across all 7 proxies and deployer privileges have been renounced.

### Step 4: Executing a Controlled UUPS Upgrade

To upgrade any deployed proxy to a verified V2 implementation without changing its address or losing storage state:

```bash
# Set TARGET_PROXY and NEW_IMPLEMENTATION in .env (optional UPGRADE_CALLDATA for V2 reinitializer)
source .env

forge script script/UpgradeVehicleRWA.s.sol:UpgradeVehicleRWA \
  --rpc-url $RPC_URL \
  --broadcast \
  --legacy \
  -vvvv
```

The script automatically reads the EIP-1967 implementation slot (`0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc`) before and after execution to verify the upgrade succeeded.

---

## 9. Off-Chain Integration (ABI Export & EIP-712 Signing)

### Export Frontend ABIs

Generate clean `.abi.json` files and typed TypeScript constants (`abi/index.ts`) for Viem, Wagmi, or Ethers.js:

```bash
forge build
node scripts/export-abi.mjs
```

### Generate EIP-712 Multi-Oracle Report Signatures

Off-chain oracle nodes sign `PeriodReport` payloads against the following EIP-712 domain:

* **Name:** `AervynxVehicleReportVerifier`
* **Version:** `1`
* **Chain ID:** `505` (DotOne Chain)
* **Verifying Contract:** `<verifierProxy address>`

Run the reference signer script (`scripts/sign-period-report.ts`):

```bash
npx ts-node scripts/sign-period-report.ts
```

---

## 10. Static Analysis & CI/CD

### Local Slither Security Scan

```bash
slither . --config-file slither.config.json
```

### GitHub Actions Workflow

Every push and pull request to `main` or `develop` triggers `.github/workflows/ci.yml`, which automatically enforces:
1. Solidity formatting verification (`forge fmt --check`).
2. Contract compilation and EIP-170 bytecode size checks (`forge build --sizes`).
3. Full unit, integration, and fuzz tests with gas reporting (`forge test -vvv --gas-report`).
4. Automated Slither static security analysis (fails pipeline on High-severity findings).

---

## 11. Author & License

**Parsa Abolhasani Rad** — Senior Full-Stack Blockchain Engineer | Aervynx Ecosystem
* **GitHub:** [github.com/ParsaAbolhasani](https://github.com/ParsaAbolhasani)
* **LinkedIn:** [linkedin.com/in/parsa-abolhasani-rad-](https://www.linkedin.com/in/parsa-abolhasani-rad-)

This project is licensed under the **MIT License** — see the [LICENSE](LICENSE) file for details.
