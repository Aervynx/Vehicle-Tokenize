// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {VehicleRWARegistry} from "../src/VehicleRWARegistry.sol";
import {VehicleProfitPool} from "../src/VehicleProfitPool.sol";
import {MaintenanceAndInsuranceVault} from "../src/MaintenanceAndInsuranceVault.sol";
import {VehicleReportVerifier} from "../src/VehicleReportVerifier.sol";
import {TelematicsOracleSync} from "../src/TelematicsOracleSync.sol";
import {EmergencyGovernanceHook} from "../src/EmergencyGovernanceHook.sol";
import {AutomatedTaxAndAuditLedger} from "../src/AutomatedTaxAndAuditLedger.sol";

interface IFoundryVm {
    function envUint(string calldata name) external view returns (uint256);
    function envAddress(string calldata name) external view returns (address);
    function envOr(string calldata name, string calldata defaultValue) external view returns (string memory);
    function envOr(string calldata name, address defaultValue) external view returns (address);
    function envOr(string calldata name, uint256 defaultValue) external view returns (uint256);
    function envOr(string calldata name, bool defaultValue) external view returns (bool);
    function addr(uint256 privateKey) external pure returns (address);
    function startBroadcast(uint256 privateKey) external;
    function stopBroadcast() external;
    function serializeUint(string calldata objectKey, string calldata valueKey, uint256 value) external returns (string memory);
    function serializeAddress(string calldata objectKey, string calldata valueKey, address value) external returns (string memory);
    function writeJson(string calldata json, string calldata path) external;
    function toString(uint256 value) external pure returns (string memory);
}

interface IAccessControlAdmin {
    function grantRole(bytes32 role, address account) external;
    function renounceRole(bytes32 role, address account) external;
}

contract VehicleERC1967Proxy {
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
        _delegate();
    }

    receive() external payable {
        _delegate();
    }

    function _delegate() internal {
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

/**
 * @title DeployVehicleRWA
 * @author Parsa Abolhasani Rad (Aervynx Ecosystem)
 * @notice End-to-end UUPS proxy deployment, wiring, role setup, and JSON export for all 7 modules.
 */
contract DeployVehicleRWA {
    bool public constant IS_SCRIPT = true;
    IFoundryVm internal constant vm =
        IFoundryVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct DeployConfig {
        address paymentToken;
        string tokenName;
        string tokenSymbol;
        address operatorWallet;
        address complianceOfficer;
        address vaultAuditor1;
        address vaultAuditor2;
        address oracleSigner1;
        address oracleSigner2;
        address iotFeeder;
        address accountant;
        uint256 monthlyWithdrawalCap;
        uint256 highValueThreshold;
        uint256 requiredHighValueApprovals;
        uint256 oracleSignatureThreshold;
        uint256 taxRateBps;
        address multisigAdmin;
        bool renounceDeployerAdmin;
    }

    struct DeployedAddresses {
        address registryImpl;
        address registryProxy;
        address vaultImpl;
        address vaultProxy;
        address profitPoolImpl;
        address profitPoolProxy;
        address telematicsImpl;
        address telematicsProxy;
        address verifierImpl;
        address verifierProxy;
        address governanceImpl;
        address governanceProxy;
        address taxLedgerImpl;
        address taxLedgerProxy;
    }

    event DeploymentCompleted(uint256 indexed chainId, DeployedAddresses deployed);
    event AdminHandoffCompleted(address indexed multisigAdmin, bool deployerRenounced);

    function run() external returns (DeployedAddresses memory deployed) {
        uint256 deployerPk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerPk);
        DeployConfig memory cfg = _loadConfig(deployer);

        vm.startBroadcast(deployerPk);
        deployed = _deployAllProxies(cfg, deployer);
        _wireHooksAndRoles(deployed, cfg);
        _handoffAdminIfConfigured(deployed, cfg, deployer);
        vm.stopBroadcast();

        emit DeploymentCompleted(block.chainid, deployed);
        _writeDeploymentJson(deployed);
    }

    function _loadConfig(address deployer) internal view returns (DeployConfig memory cfg) {
        cfg.paymentToken = vm.envAddress("PAYMENT_TOKEN");
        cfg.tokenName = vm.envOr("TOKEN_NAME", string("Aervynx Commercial Fleet"));
        cfg.tokenSymbol = vm.envOr("TOKEN_SYMBOL", string("ACFV"));
        cfg.operatorWallet = vm.envOr("OPERATOR_WALLET", deployer);
        cfg.complianceOfficer = vm.envOr("COMPLIANCE_OFFICER", deployer);
        cfg.vaultAuditor1 = vm.envOr("VAULT_AUDITOR_1", deployer);
        cfg.vaultAuditor2 = vm.envOr("VAULT_AUDITOR_2", address(0));
        cfg.oracleSigner1 = vm.envOr("ORACLE_SIGNER_1", deployer);
        cfg.oracleSigner2 = vm.envOr("ORACLE_SIGNER_2", address(0));
        cfg.iotFeeder = vm.envOr("IOT_FEEDER", deployer);
        cfg.accountant = vm.envOr("ACCOUNTANT_WALLET", deployer);
        cfg.monthlyWithdrawalCap = vm.envOr("MONTHLY_WITHDRAWAL_CAP", uint256(10_000 * 1e6));
        cfg.highValueThreshold = vm.envOr("HIGH_VALUE_THRESHOLD", uint256(3_000 * 1e6));
        cfg.requiredHighValueApprovals = vm.envOr("REQUIRED_HIGH_VALUE_APPROVALS", uint256(2));
        cfg.oracleSignatureThreshold = vm.envOr("ORACLE_SIGNATURE_THRESHOLD", uint256(2));
        cfg.taxRateBps = vm.envOr("TAX_RATE_BPS", uint256(2500));
        cfg.multisigAdmin = vm.envOr("MULTISIG_ADMIN", address(0));
        cfg.renounceDeployerAdmin = vm.envOr("RENOUNCE_DEPLOYER_ADMIN", false);
        require(cfg.paymentToken != address(0), "PAYMENT_TOKEN is required");
    }

    function _deployProxy(address impl, bytes memory initData) internal returns (address) {
        return address(new VehicleERC1967Proxy(impl, initData));
    }

    function _deployAllProxies(
        DeployConfig memory cfg,
        address deployer
    ) internal returns (DeployedAddresses memory d) {
        d.registryImpl = address(new VehicleRWARegistry());
        d.registryProxy = _deployProxy(
            d.registryImpl,
            abi.encodeWithSelector(VehicleRWARegistry.initialize.selector, cfg.tokenName, cfg.tokenSymbol, deployer)
        );

        d.vaultImpl = address(new MaintenanceAndInsuranceVault());
        d.vaultProxy = _deployProxy(
            d.vaultImpl,
            abi.encodeWithSelector(
                MaintenanceAndInsuranceVault.initialize.selector,
                cfg.paymentToken,
                deployer,
                cfg.monthlyWithdrawalCap,
                cfg.highValueThreshold,
                cfg.requiredHighValueApprovals
            )
        );

        d.profitPoolImpl = address(new VehicleProfitPool());
        d.profitPoolProxy = _deployProxy(
            d.profitPoolImpl,
            abi.encodeWithSelector(
                VehicleProfitPool.initialize.selector,
                cfg.paymentToken,
                d.registryProxy,
                cfg.operatorWallet,
                d.vaultProxy,
                deployer
            )
        );

        d.telematicsImpl = address(new TelematicsOracleSync());
        d.telematicsProxy = _deployProxy(
            d.telematicsImpl,
            abi.encodeWithSelector(TelematicsOracleSync.initialize.selector, deployer)
        );

        d.verifierImpl = address(new VehicleReportVerifier());
        d.verifierProxy = _deployProxy(
            d.verifierImpl,
            abi.encodeWithSelector(
                VehicleReportVerifier.initialize.selector,
                cfg.paymentToken,
                d.profitPoolProxy,
                deployer,
                cfg.oracleSignatureThreshold
            )
        );

        d.governanceImpl = address(new EmergencyGovernanceHook());
        d.governanceProxy = _deployProxy(
            d.governanceImpl,
            abi.encodeWithSelector(EmergencyGovernanceHook.initialize.selector, d.registryProxy, deployer)
        );

        d.taxLedgerImpl = address(new AutomatedTaxAndAuditLedger());
        d.taxLedgerProxy = _deployProxy(
            d.taxLedgerImpl,
            abi.encodeWithSelector(AutomatedTaxAndAuditLedger.initialize.selector, deployer, cfg.taxRateBps)
        );
    }

    function _wireHooksAndRoles(DeployedAddresses memory d, DeployConfig memory cfg) internal {
        VehicleRWARegistry registry = VehicleRWARegistry(d.registryProxy);
        MaintenanceAndInsuranceVault vault = MaintenanceAndInsuranceVault(d.vaultProxy);
        VehicleProfitPool profitPool = VehicleProfitPool(d.profitPoolProxy);
        VehicleReportVerifier verifier = VehicleReportVerifier(d.verifierProxy);
        EmergencyGovernanceHook governance = EmergencyGovernanceHook(d.governanceProxy);

        registry.setProfitPool(d.profitPoolProxy);
        verifier.setTelematicsOracle(d.telematicsProxy);

        profitPool.grantRole(profitPool.AUDITOR_ROLE(), d.verifierProxy);
        profitPool.grantRole(profitPool.DEFAULT_ADMIN_ROLE(), d.governanceProxy);

        vault.grantRole(vault.FLEET_MANAGER_ROLE(), cfg.operatorWallet);
        vault.grantRole(vault.DEFAULT_ADMIN_ROLE(), d.governanceProxy);
        if (cfg.vaultAuditor1 != address(0)) vault.grantRole(vault.AUDITOR_ROLE(), cfg.vaultAuditor1);
        if (cfg.vaultAuditor2 != address(0)) vault.grantRole(vault.AUDITOR_ROLE(), cfg.vaultAuditor2);

        registry.grantRole(registry.OPERATOR_ROLE(), cfg.operatorWallet);
        registry.grantRole(registry.COMPLIANCE_ROLE(), cfg.complianceOfficer);
        registry.grantRole(registry.DEFAULT_ADMIN_ROLE(), d.governanceProxy);

        if (cfg.oracleSigner1 != address(0)) verifier.grantRole(verifier.ORACLE_SIGNER_ROLE(), cfg.oracleSigner1);
        if (cfg.oracleSigner2 != address(0)) verifier.grantRole(verifier.ORACLE_SIGNER_ROLE(), cfg.oracleSigner2);

        TelematicsOracleSync(d.telematicsProxy).grantRole(
            TelematicsOracleSync(d.telematicsProxy).ORACLE_FEEDER_ROLE(),
            cfg.iotFeeder
        );
        AutomatedTaxAndAuditLedger(d.taxLedgerProxy).grantRole(
            AutomatedTaxAndAuditLedger(d.taxLedgerProxy).ACCOUNTANT_ROLE(),
            cfg.accountant
        );

        governance.setApprovedTarget(d.registryProxy, true);
        governance.setApprovedTarget(d.profitPoolProxy, true);
        governance.setApprovedTarget(d.vaultProxy, true);
    }

    function _handoffAdminIfConfigured(
        DeployedAddresses memory d,
        DeployConfig memory cfg,
        address deployer
    ) internal {
        address safeAdmin = cfg.multisigAdmin;
        if (safeAdmin == address(0) || safeAdmin == deployer) return;

        _transferModuleAdmin(d.registryProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);
        _transferModuleAdmin(d.vaultProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);
        _transferModuleAdmin(d.profitPoolProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);
        _transferModuleAdmin(d.telematicsProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);
        _transferModuleAdmin(d.verifierProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);
        _transferModuleAdmin(d.governanceProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);
        _transferModuleAdmin(d.taxLedgerProxy, safeAdmin, deployer, cfg.renounceDeployerAdmin);

        EmergencyGovernanceHook gov = EmergencyGovernanceHook(d.governanceProxy);
        gov.grantRole(gov.GUARDIAN_ROLE(), safeAdmin);
        if (cfg.renounceDeployerAdmin) gov.renounceRole(gov.GUARDIAN_ROLE(), deployer);

        emit AdminHandoffCompleted(safeAdmin, cfg.renounceDeployerAdmin);
    }

    function _transferModuleAdmin(
        address proxy,
        address newAdmin,
        address deployer,
        bool renounceDeployer
    ) internal {
        bytes32 adminRole = 0x00;
        bytes32 upgraderRole = keccak256("UPGRADER_ROLE");
        IAccessControlAdmin target = IAccessControlAdmin(proxy);
        target.grantRole(adminRole, newAdmin);
        target.grantRole(upgraderRole, newAdmin);
        if (renounceDeployer) {
            target.renounceRole(upgraderRole, deployer);
            target.renounceRole(adminRole, deployer);
        }
    }

    function _writeDeploymentJson(DeployedAddresses memory d) internal {
        string memory root = "deployment";
        vm.serializeUint(root, "chainId", block.chainid);
        vm.serializeAddress(root, "registryProxy", d.registryProxy);
        vm.serializeAddress(root, "registryImpl", d.registryImpl);
        vm.serializeAddress(root, "vaultProxy", d.vaultProxy);
        vm.serializeAddress(root, "vaultImpl", d.vaultImpl);
        vm.serializeAddress(root, "profitPoolProxy", d.profitPoolProxy);
        vm.serializeAddress(root, "profitPoolImpl", d.profitPoolImpl);
        vm.serializeAddress(root, "telematicsProxy", d.telematicsProxy);
        vm.serializeAddress(root, "telematicsImpl", d.telematicsImpl);
        vm.serializeAddress(root, "verifierProxy", d.verifierProxy);
        vm.serializeAddress(root, "verifierImpl", d.verifierImpl);
        vm.serializeAddress(root, "governanceProxy", d.governanceProxy);
        vm.serializeAddress(root, "governanceImpl", d.governanceImpl);
        vm.serializeAddress(root, "taxLedgerProxy", d.taxLedgerProxy);
        string memory finalJson = vm.serializeAddress(root, "taxLedgerImpl", d.taxLedgerImpl);

        string memory path = string.concat("deployments/vehicle-rwa-", vm.toString(block.chainid), ".json");
        vm.writeJson(finalJson, path);
    }
}
// END_OF_DEPLOY_SCRIPT
