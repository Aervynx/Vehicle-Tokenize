// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "remix_tests.sol";

import {VehicleRWARegistry} from "../src/VehicleRWARegistry.sol";
import {VehicleProfitPool} from "../src/VehicleProfitPool.sol";
import {MaintenanceAndInsuranceVault} from "../src/MaintenanceAndInsuranceVault.sol";
import {VehicleReportVerifier} from "../src/VehicleReportVerifier.sol";
import {TelematicsOracleSync} from "../src/TelematicsOracleSync.sol";
import {EmergencyGovernanceHook} from "../src/EmergencyGovernanceHook.sol";
import {AutomatedTaxAndAuditLedger} from "../src/AutomatedTaxAndAuditLedger.sol";

contract TestERC1967Proxy {
    bytes32 private constant IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    constructor(address implementation, bytes memory initData) {
        require(implementation.code.length > 0, "Invalid implementation");
        assembly {
            sstore(IMPLEMENTATION_SLOT, implementation)
        }
        if (initData.length > 0) {
            (bool success, bytes memory returndata) = implementation.delegatecall(initData);
            if (!success) {
                assembly {
                    revert(add(returndata, 32), mload(returndata))
                }
            }
        }
    }

    fallback() external payable {
        assembly {
            let impl := sload(IMPLEMENTATION_SLOT)
            calldatacopy(0, 0, calldatasize())
            let result := delegatecall(gas(), impl, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}

contract MockUSDT6 {
    string public constant name = "Mock Tether USD";
    string public constant symbol = "USDT";
    uint8 public constant decimals = 6;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        require(to != address(0), "Invalid recipient");
        totalSupply += amount;
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "Insufficient allowance");
        unchecked { allowance[from][msg.sender] = allowed - amount; }
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0), "Invalid recipient");
        uint256 bal = balanceOf[from];
        require(bal >= amount, "Insufficient balance");
        unchecked {
            balanceOf[from] = bal - amount;
            balanceOf[to] += amount;
        }
    }
}

contract InvestorActor {
    function delegateSelf(address registry) external {
        VehicleRWARegistry(registry).delegate(address(this));
    }

    function transferUnits(address registry, address to, uint256 amount) external {
        require(VehicleRWARegistry(registry).transfer(to, amount), "Transfer failed");
    }

    function claim(address profitPool) external {
        VehicleProfitPool(profitPool).claimReward();
    }

    function createProposal(
        address governance,
        EmergencyGovernanceHook.ProposalType pType,
        bytes32 assetId,
        address target,
        bytes calldata callData,
        bytes32 evidenceHash
    ) external returns (uint256) {
        return EmergencyGovernanceHook(governance).createProposal(
            pType, assetId, target, callData, evidenceHash
        );
    }

    function vote(address governance, uint256 proposalId, bool support) external {
        EmergencyGovernanceHook(governance).castVote(proposalId, support);
    }
}

contract AuditorActor {
    function approve(address vault, uint256 claimId) external {
        MaintenanceAndInsuranceVault(vault).approveClaim(claimId);
    }

    function executeQueued(address vault, uint256 claimId) external {
        MaintenanceAndInsuranceVault(vault).executeQueuedClaim(claimId);
    }
}

/**
 * @title VehicleRWAIntegrationTest
 * @author Parsa Abolhasani Rad (Aervynx Ecosystem)
 * @notice End-to-end Remix integration test covering all 7 UUPS modules.
 */
contract VehicleRWAIntegrationTest {
    uint256 internal constant USDT = 1e6;
    uint256 internal constant RWA_UNIT = 1e18;
    bytes32 internal constant ASSET_VAN_01 = keccak256("VAN_FLEET_01");

    MockUSDT6 public usdt;
    VehicleRWARegistry public registry;
    VehicleProfitPool public profitPool;
    MaintenanceAndInsuranceVault public vault;
    VehicleReportVerifier public verifier;
    TelematicsOracleSync public telematics;
    EmergencyGovernanceHook public governance;
    AutomatedTaxAndAuditLedger public taxLedger;

    InvestorActor public investorA;
    InvestorActor public investorB;
    AuditorActor public auditor1;
    AuditorActor public auditor2;

    address public operator = address(0x2222);
    address public repairShop = address(0x4444);

    function beforeAll() public {
        usdt = new MockUSDT6();
        investorA = new InvestorActor();
        investorB = new InvestorActor();
        auditor1 = new AuditorActor();
        auditor2 = new AuditorActor();

        registry = VehicleRWARegistry(address(new TestERC1967Proxy(
            address(new VehicleRWARegistry()),
            abi.encodeWithSelector(
                VehicleRWARegistry.initialize.selector,
                "Aervynx Commercial Fleet",
                "ACFV",
                address(this)
            )
        )));

        vault = MaintenanceAndInsuranceVault(address(new TestERC1967Proxy(
            address(new MaintenanceAndInsuranceVault()),
            abi.encodeWithSelector(
                MaintenanceAndInsuranceVault.initialize.selector,
                address(usdt),
                address(this),
                10_000 * USDT,
                3_000 * USDT,
                2
            )
        )));

        profitPool = VehicleProfitPool(address(new TestERC1967Proxy(
            address(new VehicleProfitPool()),
            abi.encodeWithSelector(
                VehicleProfitPool.initialize.selector,
                address(usdt),
                address(registry),
                operator,
                address(vault),
                address(this)
            )
        )));

        telematics = TelematicsOracleSync(address(new TestERC1967Proxy(
            address(new TelematicsOracleSync()),
            abi.encodeWithSelector(TelematicsOracleSync.initialize.selector, address(this))
        )));

        verifier = VehicleReportVerifier(address(new TestERC1967Proxy(
            address(new VehicleReportVerifier()),
            abi.encodeWithSelector(
                VehicleReportVerifier.initialize.selector,
                address(usdt),
                address(profitPool),
                address(this),
                2
            )
        )));

        governance = EmergencyGovernanceHook(address(new TestERC1967Proxy(
            address(new EmergencyGovernanceHook()),
            abi.encodeWithSelector(
                EmergencyGovernanceHook.initialize.selector,
                address(registry),
                address(this)
            )
        )));

        taxLedger = AutomatedTaxAndAuditLedger(address(new TestERC1967Proxy(
            address(new AutomatedTaxAndAuditLedger()),
            abi.encodeWithSelector(
                AutomatedTaxAndAuditLedger.initialize.selector,
                address(this),
                2500
            )
        )));

        // Wire cross-contract hooks and permissions
        registry.setProfitPool(address(profitPool));
        verifier.setTelematicsOracle(address(telematics));
        profitPool.grantRole(profitPool.AUDITOR_ROLE(), address(verifier));
        vault.grantRole(vault.AUDITOR_ROLE(), address(auditor1));
        vault.grantRole(vault.AUDITOR_ROLE(), address(auditor2));
        governance.setApprovedTarget(address(profitPool), true);
        governance.setApprovedTarget(address(vault), true);

        address[] memory wl = new address[](3);
        wl[0] = address(this);
        wl[1] = address(investorA);
        wl[2] = address(investorB);
        registry.batchSetWhitelist(wl, true);

        // Register 1,000 units: SPV 50%, investorA 40%, investorB 10%
        registry.registerVehicle(ASSET_VAN_01, address(this), 1_000 * RWA_UNIT);
        require(registry.transfer(address(investorA), 400 * RWA_UNIT), "Init A failed");
        require(registry.transfer(address(investorB), 100 * RWA_UNIT), "Init B failed");

        registry.delegate(address(this));
        investorA.delegateSelf(address(registry));
        investorB.delegateSelf(address(registry));
    }

    function check1_TelematicsSyncAndRollbackProtection() public {
        telematics.syncTelemetry(ASSET_VAN_01, 12_500, 420, 1150, 75, keccak256("TEL_01"));
        Assert.equal(telematics.getRecommendedReserveBps(ASSET_VAN_01), 1500, "Health 75 should require 15%");

        bool rollbackReverted = false;
        try telematics.syncTelemetry(ASSET_VAN_01, 12_000, 430, 1150, 75, keccak256("TEL_RB")) {} catch {
            rollbackReverted = true;
        }
        Assert.ok(rollbackReverted, "Odometer rollback must revert");
    }

    function check2_ProfitWaterfallAndRewardSyncHook() public {
        // Period 1: Gross 100k, OPEX 10k, Reserve 15k -> Net 75k (37.5k Investors / 37.5k Operator)
        usdt.mint(address(this), 100_000 * USDT);
        usdt.approve(address(profitPool), 100_000 * USDT);
        profitPool.finalizePeriod(keccak256("PERIOD_2026_01"), 100_000 * USDT, 10_000 * USDT, 15_000 * USDT);

        Assert.equal(usdt.balanceOf(operator), 47_500 * USDT, "Operator balance mismatch");
        Assert.equal(vault.vaultBalance(), 15_000 * USDT, "Vault reserve mismatch");
        Assert.equal(profitPool.earned(address(investorA)), 15_000 * USDT, "InvestorA P1 mismatch");
        Assert.equal(profitPool.earned(address(investorB)), 3_750 * USDT, "InvestorB P1 mismatch");

        // Transfer 200 units from A to B BEFORE claiming Period 1 rewards
        investorA.transferUnits(address(registry), address(investorB), 200 * RWA_UNIT);

        Assert.equal(profitPool.earned(address(investorA)), 15_000 * USDT, "Sync hook lost A yield");
        Assert.equal(profitPool.earned(address(investorB)), 3_750 * USDT, "Sync hook distorted B yield");

        investorA.claim(address(profitPool));
        Assert.equal(usdt.balanceOf(address(investorA)), 15_000 * USDT, "Claimed USDT mismatch");
        Assert.equal(profitPool.earned(address(investorA)), 0, "Remaining should be 0");

        // Period 2: A holds 20%, B holds 30% -> Investor pool 15k (A: 3k, B: 4.5k + 3.75k)
        usdt.mint(address(this), 40_000 * USDT);
        usdt.approve(address(profitPool), 40_000 * USDT);
        profitPool.finalizePeriod(keccak256("PERIOD_2026_02"), 40_000 * USDT, 4_000 * USDT, 6_000 * USDT);

        Assert.equal(profitPool.earned(address(investorA)), 3_000 * USDT, "InvestorA P2 mismatch");
        Assert.equal(profitPool.earned(address(investorB)), 8_250 * USDT, "InvestorB P2 mismatch");
        Assert.equal(vault.vaultBalance(), 21_000 * USDT, "Vault cumulative reserve mismatch");
    }

    function check3_VaultMultiSigTimelockVetoAndMonthlyCap() public {
        uint256 claim1 = vault.submitClaim(
            ASSET_VAN_01,
            MaintenanceAndInsuranceVault.ClaimType.ACCIDENT_REPAIR,
            repairShop,
            4_000 * USDT,
            keccak256("INV_01")
        );

        auditor1.approve(address(vault), claim1);
        Assert.equal(
            uint256(vault.getClaim(claim1).status),
            uint256(MaintenanceAndInsuranceVault.ClaimStatus.PENDING),
            "Should remain PENDING after 1 sig"
        );

        auditor2.approve(address(vault), claim1);
        Assert.equal(
            uint256(vault.getClaim(claim1).status),
            uint256(MaintenanceAndInsuranceVault.ClaimStatus.QUEUED),
            "Should be QUEUED after 2 sigs"
        );

        bool earlyExecReverted = false;
        try auditor1.executeQueued(address(vault), claim1) {} catch { earlyExecReverted = true; }
        Assert.ok(earlyExecReverted, "Early execution before timelock must revert");

        vault.cancelQueuedClaim(claim1);
        Assert.equal(
            uint256(vault.getClaim(claim1).status),
            uint256(MaintenanceAndInsuranceVault.ClaimStatus.CANCELLED),
            "Admin veto should cancel claim"
        );

        // Set delay to 0 temporarily inside Remix VM to verify multi-sig payout & monthly cap
        vault.setHighValueTimelockDelay(0);

        uint256 claim2 = vault.submitClaim(
            ASSET_VAN_01,
            MaintenanceAndInsuranceVault.ClaimType.MAINTENANCE,
            repairShop,
            6_000 * USDT,
            keccak256("INV_02")
        );
        auditor1.approve(address(vault), claim2);
        auditor2.approve(address(vault), claim2);

        Assert.equal(usdt.balanceOf(repairShop), 6_000 * USDT, "Repair shop payout mismatch");
        Assert.equal(vault.remainingMonthlyAllowance(), 4_000 * USDT, "Remaining cap mismatch");

        uint256 claim3 = vault.submitClaim(
            ASSET_VAN_01,
            MaintenanceAndInsuranceVault.ClaimType.EMERGENCY,
            repairShop,
            5_000 * USDT,
            keccak256("INV_03")
        );
        auditor1.approve(address(vault), claim3);

        bool capReverted = false;
        try auditor2.approve(address(vault), claim3) {} catch { capReverted = true; }
        Assert.ok(capReverted, "Exceeding monthly cap must revert");

        vault.setHighValueTimelockDelay(24 hours);
    }

    function check4_ReportVerifierDigestAndGuards() public {
        VehicleReportVerifier.PeriodReport memory lowReserveReport = VehicleReportVerifier.PeriodReport({
            periodId: keccak256("PERIOD_2026_03"),
            assetId: ASSET_VAN_01,
            grossRevenue: 10_000 * USDT,
            opex: 1_000 * USDT,
            reserve: 500 * USDT,
            fleetHealthIndex: 75,
            telemetryRoot: keccak256("ROOT_03"),
            deadline: block.timestamp + 1 hours,
            nonce: 0
        });

        Assert.notEqual(verifier.domainSeparator(), bytes32(0), "Domain separator zero");
        Assert.notEqual(verifier.getDigest(lowReserveReport), bytes32(0), "Digest zero");

        bytes[] memory emptySigs = new bytes[](0);
        (bool isValid, uint256 validCount) = verifier.verifySignatures(lowReserveReport, emptySigs);
        Assert.ok(!isValid && validCount == 0, "Empty sigs must fail");

        bool settleReverted = false;
        try verifier.submitAndSettleReport(lowReserveReport, emptySigs) {} catch { settleReverted = true; }
        Assert.ok(settleReverted, "Low reserve or missing sigs must revert");
    }

    function check5_GovernanceSnapshotAntiDoubleVoting() public {
        uint256 proposalId = investorA.createProposal(
            address(governance),
            EmergencyGovernanceHook.ProposalType.EMERGENCY_PAUSE,
            ASSET_VAN_01,
            address(profitPool),
            abi.encodeWithSelector(VehicleProfitPool.pause.selector),
            keccak256("EVIDENCE_01")
        );

        investorA.vote(address(governance), proposalId, true);

        uint256 remainingA = registry.balanceOf(address(investorA));
        if (remainingA > 0) {
            investorA.transferUnits(address(registry), address(investorB), remainingA);
        }

        investorB.vote(address(governance), proposalId, true);

        EmergencyGovernanceHook.Proposal memory prop = governance.getProposal(proposalId);
        Assert.equal(prop.forVotes, 500 * RWA_UNIT, "Snapshot voting must prevent double voting");

        bool doubleVoteReverted = false;
        try investorA.vote(address(governance), proposalId, true) {} catch { doubleVoteReverted = true; }
        Assert.ok(doubleVoteReverted, "Duplicate vote must revert");

        governance.cancelProposal(proposalId);
        Assert.equal(
            uint256(governance.getProposal(proposalId).status),
            uint256(EmergencyGovernanceHook.ProposalStatus.CANCELLED),
            "Guardian should cancel proposal"
        );
    }

    function check6_TaxAndAuditLedgerRecording() public {
        uint256 entryId = taxLedger.recordPeriodEntry(
            AutomatedTaxAndAuditLedger.EntryInput({
                periodId: keccak256("PERIOD_2026_01"),
                assetId: ASSET_VAN_01,
                grossRevenue: 100_000 * USDT,
                deductibleOpex: 10_000 * USDT,
                depreciationAmount: 5_000 * USDT,
                reserveAllocation: 15_000 * USDT,
                investorDistribution: 37_500 * USDT,
                operatorDistribution: 37_500 * USDT,
                auditDocHash: keccak256("AUDIT_PDF_01")
            })
        );

        AutomatedTaxAndAuditLedger.LedgerEntry memory entry = taxLedger.getEntry(entryId);
        Assert.equal(entry.taxableIncome, 85_000 * USDT, "Taxable income mismatch");
        Assert.equal(entry.estimatedTax, 21_250 * USDT, "Estimated 25% tax mismatch");
        Assert.equal(taxLedger.accumulatedDepreciationByAsset(ASSET_VAN_01), 5_000 * USDT, "Depreciation mismatch");

        uint256 adjId = taxLedger.recordAdjustment(
            entryId,
            -int256(1_000 * USDT),
            -int256(250 * USDT),
            keccak256("ADJ_DOC_01")
        );
        Assert.equal(taxLedger.getAdjustment(adjId).originalEntryId, entryId, "Adjustment link mismatch");
    }
}
// End of VehicleRWAIntegration.t.sol
