// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IUpgradeVm {
    function envUint(string calldata name) external view returns (uint256);
    function envAddress(string calldata name) external view returns (address);
    function envOr(string calldata name, bytes calldata defaultValue) external view returns (bytes memory);
    function load(address target, bytes32 slot) external view returns (bytes32);
    function startBroadcast(uint256 privateKey) external;
    function stopBroadcast() external;
}

interface IUUPSUpgradeable {
    function upgradeToAndCall(address newImplementation, bytes memory data) external payable;
}

/**
 * @title UpgradeVehicleRWA
 * @author Parsa Abolhasani Rad (Aervynx Ecosystem)
 * @notice Executes a verified UUPS upgradeToAndCall against any deployed protocol proxy.
 */
contract UpgradeVehicleRWA {
    bool public constant IS_SCRIPT = true;

    IUpgradeVm internal constant vm =
        IUpgradeVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    event ProxyUpgraded(
        address indexed proxy,
        address indexed previousImplementation,
        address indexed newImplementation
    );

    function run() external {
        uint256 upgraderPk = vm.envUint("PRIVATE_KEY");
        address proxy = vm.envAddress("TARGET_PROXY");
        address newImpl = vm.envAddress("NEW_IMPLEMENTATION");
        bytes memory initCallData = vm.envOr("UPGRADE_CALLDATA", bytes(""));

        require(proxy.code.length > 0, "Invalid proxy address");
        require(newImpl.code.length > 0, "Invalid implementation address");

        address oldImpl = address(uint160(uint256(vm.load(proxy, IMPLEMENTATION_SLOT))));
        require(oldImpl != newImpl, "New implementation equals current");

        vm.startBroadcast(upgraderPk);
        IUUPSUpgradeable(proxy).upgradeToAndCall(newImpl, initCallData);
        vm.stopBroadcast();

        address verifiedImpl = address(uint160(uint256(vm.load(proxy, IMPLEMENTATION_SLOT))));
        require(verifiedImpl == newImpl, "Upgrade verification failed");

        emit ProxyUpgraded(proxy, oldImpl, newImpl);
    }
}
