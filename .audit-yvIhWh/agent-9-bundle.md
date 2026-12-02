### src/authorisation/abstract/Authorisable.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {EIP712Upgradeable} from "@openzeppelin/contracts-upgradeable/utils/cryptography/EIP712Upgradeable.sol";
import {ERC165Upgradeable} from "@openzeppelin/contracts-upgradeable/utils/introspection/ERC165Upgradeable.sol";
import {NoncesUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/NoncesUpgradeable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IAuthorisable} from "../interfaces/IAuthorisable.sol";

/// @title Authorisable
/// @notice Abstract contract that lets accounts authorise others to act on their behalf. See {IAuthorisable}.
/// @dev Inheriting contracts decide which operations are gated on `_requireSenderAuthorised` or `_isSenderAuthorised`.
///      Authorisations and signatures are scoped to each inheriting contract, since the EIP-712 domain binds
///      `address(this)`. Provides an internal initializer for EIP-1167-compatible inheriting contracts.
abstract contract Authorisable is IAuthorisable, ERC165Upgradeable, EIP712Upgradeable, NoncesUpgradeable {
    /// @notice EIP-712 typehash of `Authorisation`.
    bytes32 public constant AUTHORISATION_TYPEHASH = keccak256(
        "Authorisation(address authoriser,address authorised,bool isAuthorised,uint256 nonce,uint256 deadline)"
    );

    mapping(address authoriser => mapping(address authorised => bool)) private _isAuthorised;

    /// @notice Emitted when an authorisation is set.
    /// @param caller The account that submitted the authorisation.
    /// @param authoriser The account granting or revoking the authorisation.
    /// @param authorised The account whose authorisation is updated.
    /// @param newIsAuthorised New authorisation status.
    event AuthorisationSet(
        address indexed caller, address indexed authoriser, address indexed authorised, bool newIsAuthorised
    );

    /// @notice Reverts when the caller acts on behalf of an account that has not authorised it.
    /// @param onBehalfOf The account the caller acted on behalf of.
    /// @param caller The unauthorised caller.
    error Unauthorised(address onBehalfOf, address caller);
    /// @notice Reverts when setting an authorisation to its current status.
    /// @param authoriser The account granting or revoking the authorisation.
    /// @param authorised The account whose authorisation is already set.
    error AuthorisationAlreadySet(address authoriser, address authorised);
    /// @notice Reverts when a signed authorisation is submitted after its deadline.
    /// @param deadline The authorisation's deadline.
    error SignatureExpired(uint256 deadline);
    /// @notice Reverts when a signed authorisation was not signed by its authoriser.
    /// @param signer The account that signed the authorisation.
    /// @param authoriser The authorisation's authoriser.
    error InvalidSigner(address signer, address authoriser);

    /// @notice Initializes Authorisable state for an inheriting contract.
    /// @dev Must be called from the inheriting contract's initializer.
    /// @param name EIP-712 domain name.
    /// @param version EIP-712 domain version; changing it invalidates outstanding signatures.
    function _initializeAuthorisable(string memory name, string memory version) internal onlyInitializing {
        __EIP712_init(name, version);
    }

    /// @inheritdoc IAuthorisable
    function setAuthorisation(address authorised, bool newIsAuthorised) external {
        if (newIsAuthorised == _isAuthorised[msg.sender][authorised]) {
            revert AuthorisationAlreadySet(msg.sender, authorised);
        }

        _isAuthorised[msg.sender][authorised] = newIsAuthorised;
        emit AuthorisationSet(msg.sender, msg.sender, authorised, newIsAuthorised);
    }

    /// @inheritdoc IAuthorisable
    /// @dev Deliberately does not revert when the authorisation is already set, since the revert would roll back the
    ///      nonce consumption, which is a desired side effect:
    ///      - It is how an authoriser cancels a pending signature: signing and submitting a no-op for the same nonce
    ///        invalidates it, as there is no separate nonce-cancelling function.
    ///      - It keeps every signature single-use. `setAuthorisation` does not consume nonces, so without this a
    ///        signature submitted after its value was set directly would stay live, and could be replayed later to undo
    ///        a subsequent direct change at a time the authoriser did not choose.
    ///      - It spares relayers, who do not control submission timing, from reverting on a harmless no-op.
    function setAuthorisationWithSig(Authorisation calldata authorisation, Signature calldata signature) external {
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > authorisation.deadline) revert SignatureExpired(authorisation.deadline);
        _useCheckedNonce(authorisation.authoriser, authorisation.nonce);

        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(AUTHORISATION_TYPEHASH, authorisation)));
        address signer = ECDSA.recover(digest, signature.v, signature.r, signature.s);
        if (signer != authorisation.authoriser) revert InvalidSigner(signer, authorisation.authoriser);

        _isAuthorised[authorisation.authoriser][authorisation.authorised] = authorisation.isAuthorised;
        emit AuthorisationSet(
            msg.sender, authorisation.authoriser, authorisation.authorised, authorisation.isAuthorised
        );
    }

    /// @inheritdoc IAuthorisable
    function isAuthorised(address authoriser, address authorised) external view returns (bool) {
        return _isAuthorised[authoriser][authorised];
    }

    /// @inheritdoc IAuthorisable
    // forge-lint: disable-next-line(mixed-case-function)
    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @inheritdoc IAuthorisable
    function nonces(address authoriser) public view override(IAuthorisable, NoncesUpgradeable) returns (uint256) {
        return super.nonces(authoriser);
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view virtual override returns (bool) {
        return interfaceId == type(IAuthorisable).interfaceId || super.supportsInterface(interfaceId);
    }

    /// @dev Whether the caller is `onBehalfOf` or authorised by it.
    function _isSenderAuthorised(address onBehalfOf) internal view returns (bool) {
        return msg.sender == onBehalfOf || _isAuthorised[onBehalfOf][msg.sender];
    }

    /// @dev Reverts unless the caller is `onBehalfOf` or authorised by it.
    function _requireSenderAuthorised(address onBehalfOf) internal view {
        if (!_isSenderAuthorised(onBehalfOf)) revert Unauthorised(onBehalfOf, msg.sender);
    }
}
```

### src/factories/abstract/CloneFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";

import {ICloneFactory} from "../interfaces/ICloneFactory.sol";
import {FactoryLib} from "../lib/FactoryLib.sol";

/// @title  CloneFactory
/// @notice Base for a Specific Factory: holds one fixed Implementation, clones it deterministically, and dispatches
///         initialization of the clone.
/// @dev    Permissionless and non-upgradeable — `IMPLEMENTATION` never changes, so every clone delegatecalls the same
///         logic forever.
abstract contract CloneFactory is ICloneFactory {
    /// @inheritdoc ICloneFactory
    address public immutable IMPLEMENTATION;

    /// @notice Thrown when the constructor is given an `implementation` with no code.
    error ImplementationNotContract();

    /// @param implementation Implementation contract every clone from this factory delegatecalls to
    constructor(address implementation) {
        if (implementation.code.length == 0) revert ImplementationNotContract();
        IMPLEMENTATION = implementation;
    }

    /// @inheritdoc ICloneFactory
    function clone(bytes32 salt, bytes calldata data) external override(ICloneFactory) returns (address instance) {
        instance = Clones.cloneDeterministic(IMPLEMENTATION, FactoryLib.callerSalt(msg.sender, salt));
        emit Cloned(instance, salt);
        _initialize(instance, data);
    }

    /// @inheritdoc ICloneFactory
    function predictAddress(address caller, bytes32 salt)
        external
        view
        override(ICloneFactory)
        returns (address predicted)
    {
        return Clones.predictDeterministicAddress(IMPLEMENTATION, FactoryLib.callerSalt(caller, salt), address(this));
    }

    /// @notice Decodes `data` and initializes `instance`'s Implementation.
    /// @dev    Concrete factories implement this; the encoded shape differs per Implementation.
    /// @param  instance Clone to initialize
    /// @param  data ABI-encoded initialization fields for `instance`'s Implementation
    function _initialize(address instance, bytes calldata data) internal virtual;
}
```

### src/factories/abstract/FactoryRegistry.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

import {ICloneFactory} from "../interfaces/ICloneFactory.sol";
import {IFactoryRegistry} from "../interfaces/IFactoryRegistry.sol";
import {FactoryLib} from "../lib/FactoryLib.sol";

/// @title  FactoryRegistry
/// @notice Base for a Factory Registry: an owner-curated allow-list of Clone Factories that `_clone`/`predictAddress`
///         may be routed through.
/// @dev    Owner-gated wiring since registering/removing a Clone Factory is a privileged action. `_clone` is left to
///         the inheriting contract to expose.
abstract contract FactoryRegistry is IFactoryRegistry, Ownable {
    using EnumerableSet for EnumerableSet.AddressSet;

    EnumerableSet.AddressSet private _cloneFactories;

    /// @notice Emitted when a Clone Factory is registered.
    /// @param  cloneFactory Newly registered Clone Factory address
    event CloneFactoryRegistered(address indexed cloneFactory);

    /// @notice Emitted when a Clone Factory is removed from the registry.
    /// @param  cloneFactory Removed Clone Factory address
    event CloneFactoryRemoved(address indexed cloneFactory);

    /// @notice Thrown when `registerCloneFactory` is given an address with no code.
    error CloneFactoryNotContract();

    /// @notice Thrown when a Clone Factory is not registered.
    /// @param  cloneFactory Unregistered Clone Factory address
    error CloneFactoryNotRegistered(address cloneFactory);

    /// @notice Thrown when a Clone Factory is already registered.
    /// @param  cloneFactory Already-registered Clone Factory address
    error CloneFactoryAlreadyRegistered(address cloneFactory);

    /// @param  owner_ Initial owner, authorised to register/remove Clone Factories
    constructor(address owner_) Ownable(owner_) {}

    /// @notice Registers a Clone Factory, allowing it to be routed through by `_clone`/`predictAddress`.
    /// @dev    Reverts if `cloneFactory` has no code, or is already registered.
    /// @param  cloneFactory_ Clone Factory address to register
    function registerCloneFactory(address cloneFactory_) external onlyOwner {
        if (cloneFactory_.code.length == 0) revert CloneFactoryNotContract();
        if (!_cloneFactories.add(cloneFactory_)) revert CloneFactoryAlreadyRegistered(cloneFactory_);
        emit CloneFactoryRegistered(cloneFactory_);
    }

    /// @notice Removes a Clone Factory from the registry, freeing it for re-registration.
    /// @dev    Reverts if `cloneFactory` is not registered.
    /// @param  cloneFactory_ Clone Factory address to remove
    function removeCloneFactory(address cloneFactory_) external onlyOwner {
        if (!_cloneFactories.remove(cloneFactory_)) revert CloneFactoryNotRegistered(cloneFactory_);
        emit CloneFactoryRemoved(cloneFactory_);
    }

    /// @inheritdoc IFactoryRegistry
    function isCloneFactory(address cloneFactory_) external view override(IFactoryRegistry) returns (bool registered) {
        return _cloneFactories.contains(cloneFactory_);
    }

    /// @inheritdoc IFactoryRegistry
    /// @dev No ordering is guaranteed once a Clone Factory has been removed — removal swaps the last entry into its
    ///      slot.
    function cloneFactories() external view override(IFactoryRegistry) returns (address[] memory list) {
        return _cloneFactories.values();
    }

    /// @inheritdoc IFactoryRegistry
    function cloneFactoriesLength() external view override(IFactoryRegistry) returns (uint256 length) {
        return _cloneFactories.length();
    }

    /// @inheritdoc IFactoryRegistry
    /// @dev No ordering is guaranteed once a Clone Factory has been removed — removal swaps the last entry into its
    ///      slot.
    function cloneFactoryAt(uint256 index) external view override(IFactoryRegistry) returns (address cloneFactory) {
        return _cloneFactories.at(index);
    }

    /// @inheritdoc IFactoryRegistry
    function predictAddress(address cloneFactory_, address caller, bytes32 salt)
        external
        view
        override(IFactoryRegistry)
        returns (address predicted)
    {
        _requireCloneFactoryRegistered(cloneFactory_);
        return ICloneFactory(cloneFactory_).predictAddress(address(this), FactoryLib.callerSalt(caller, salt));
    }

    /// @notice Deploys a new instance through `cloneFactory_`, binding `salt` to the caller.
    /// @param  cloneFactory_ Registered Clone Factory address to deploy through
    /// @param  salt Caller-chosen salt
    /// @param  data ABI-encoded initialization fields for the new instance
    /// @return instance Address of the freshly deployed instance
    function _clone(address cloneFactory_, bytes32 salt, bytes calldata data) internal returns (address instance) {
        _requireCloneFactoryRegistered(cloneFactory_);
        return ICloneFactory(cloneFactory_).clone(FactoryLib.callerSalt(msg.sender, salt), data);
    }

    /// @notice Reverts unless `cloneFactory` is registered.
    /// @param  cloneFactory_ Clone Factory address to check
    function _requireCloneFactoryRegistered(address cloneFactory_) internal view {
        if (!_cloneFactories.contains(cloneFactory_)) revert CloneFactoryNotRegistered(cloneFactory_);
    }
}
```

### src/factories/hooks/modules/NominalCapsHookReceiverFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../abstract/CloneFactory.sol";
import {NominalCapsHookReceiver} from "../../../hooks/modules/NominalCapsHookReceiver.sol";
import {CapsHookReceiver} from "../../../hooks/modules/abstract/CapsHookReceiver.sol";
import {IVersioned} from "../../../interfaces/IVersioned.sol";

/// @title  NominalCapsHookReceiverFactory
/// @notice Specific Factory that clones and initializes `NominalCapsHookReceiver`.
contract NominalCapsHookReceiverFactory is CloneFactory {
    /// @param implementation `NominalCapsHookReceiver` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "NominalCapsHookReceiver1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address defaultAdmin, address capsConfigurator, CapsHookReceiver.PoolCapConfig[] memory initialCaps) =
            abi.decode(data, (address, address, CapsHookReceiver.PoolCapConfig[]));

        NominalCapsHookReceiver(instance).initialize(defaultAdmin, capsConfigurator, initialCaps);
    }
}
```

### src/factories/hooks/modules/PauseHookReceiverFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../abstract/CloneFactory.sol";
import {PauseHookReceiver} from "../../../hooks/modules/PauseHookReceiver.sol";
import {IVersioned} from "../../../interfaces/IVersioned.sol";

/// @title  PauseHookReceiverFactory
/// @notice Specific Factory that clones and initialises `PauseHookReceiver`.
contract PauseHookReceiverFactory is CloneFactory {
    /// @param implementation `PauseHookReceiver` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "PauseHookReceiver1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address defaultAdmin, address[] memory pauseConfigurators, address unpauseConfigurator) =
            abi.decode(data, (address, address[], address));

        PauseHookReceiver(instance).initialize(defaultAdmin, pauseConfigurators, unpauseConfigurator);
    }
}
```

### src/factories/hooks/modules/UsdCapsHookReceiverFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../abstract/CloneFactory.sol";
import {UsdCapsHookReceiver} from "../../../hooks/modules/UsdCapsHookReceiver.sol";
import {CapsHookReceiver} from "../../../hooks/modules/abstract/CapsHookReceiver.sol";
import {IVersioned} from "../../../interfaces/IVersioned.sol";

/// @title  UsdCapsHookReceiverFactory
/// @notice Specific Factory that clones and initializes `UsdCapsHookReceiver`.
contract UsdCapsHookReceiverFactory is CloneFactory {
    /// @param implementation `UsdCapsHookReceiver` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "UsdCapsHookReceiver1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address capsConfigurator,
            address oracleUpdater,
            address oracle,
            CapsHookReceiver.PoolCapConfig[] memory initialCaps
        ) = abi.decode(data, (address, address, address, address, CapsHookReceiver.PoolCapConfig[]));

        UsdCapsHookReceiver(instance).initialize(defaultAdmin, capsConfigurator, oracleUpdater, oracle, initialCaps);
    }
}
```

### src/factories/hooks/modules/WhitelistHookReceiverFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../abstract/CloneFactory.sol";
import {WhitelistHookReceiver} from "../../../hooks/modules/WhitelistHookReceiver.sol";
import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {Whitelistable} from "../../../whitelist/abstract/Whitelistable.sol";

/// @title  WhitelistHookReceiverFactory
/// @notice Specific Factory that clones and initializes `WhitelistHookReceiver`.
contract WhitelistHookReceiverFactory is CloneFactory {
    /// @param implementation `WhitelistHookReceiver` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "WhitelistHookReceiver1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address defaultAdmin, address whitelistConfigurator, Whitelistable.WhitelistUpdate[] memory updates) =
            abi.decode(data, (address, address, Whitelistable.WhitelistUpdate[]));

        WhitelistHookReceiver(instance).initialize(defaultAdmin, whitelistConfigurator, updates);
    }
}
```

### src/factories/hooks/MultiHookReceiverFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {MultiHookReceiver} from "../../hooks/MultiHookReceiver.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";

/// @title  MultiHookReceiverFactory
/// @notice Specific Factory that clones and initializes `MultiHookReceiver`.
contract MultiHookReceiverFactory is CloneFactory {
    /// @param implementation `MultiHookReceiver` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "MultiHookReceiver1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address hookReceiversUpdater,
            address[] memory hookCallers,
            MultiHookReceiver.HookReceiverConfig[] memory configs
        ) = abi.decode(data, (address, address, address[], MultiHookReceiver.HookReceiverConfig[]));

        MultiHookReceiver(instance).initialize(defaultAdmin, hookReceiversUpdater, hookCallers, configs);
    }
}
```

### src/factories/LendingAppFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../interfaces/IVersioned.sol";
import {FactoryRegistry} from "./abstract/FactoryRegistry.sol";
import {ILendingAppFactory} from "./interfaces/ILendingAppFactory.sol";

/// @title  LendingAppFactory
/// @notice Single entry point for deploying a whole lending app instance. See {ILendingAppFactory}.
contract LendingAppFactory is ILendingAppFactory, FactoryRegistry {
    /// @param  owner_ Initial owner, authorised to register/remove Clone Factories
    constructor(address owner_) FactoryRegistry(owner_) {}

    /// @inheritdoc ILendingAppFactory
    function deploy(ModuleConfig[] calldata modules)
        external
        override(ILendingAppFactory)
        returns (DeployedModule[] memory deployed)
    {
        deployed = new DeployedModule[](modules.length);
        for (uint256 i = 0; i < modules.length; i++) {
            address cloneFactory = modules[i].cloneFactory;

            address instance = _clone(cloneFactory, modules[i].salt, modules[i].data);
            deployed[i] = DeployedModule({cloneFactory: cloneFactory, instance: instance});

            emit ModuleDeployed(msg.sender, cloneFactory, instance);
        }
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "LendingAppFactory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }
}
```

### src/factories/lending-core/LendingCoreFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {LendingCore} from "../../lending-core/LendingCore.sol";
import {CloneFactory} from "../abstract/CloneFactory.sol";

/// @title  LendingCoreFactory
/// @notice Specific Factory that clones and initializes `LendingCore`.
contract LendingCoreFactory is CloneFactory {
    /// @param implementation `LendingCore` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "LendingCore1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address loanEvaluator,
            address liquidationEngine,
            address defaultAdmin,
            address hookUpdater,
            address initialHookReceiver,
            uint256 initialBeforeHookBitmap,
            uint256 initialAfterHookBitmap,
            address poolLister,
            address loanUpdater,
            address liquidationUpdater,
            address badDebtConfigurator,
            address metadataConfigurator,
            bool initialSocialiseBadDebt,
            string memory jsonPayload,
            address[] memory initialPools
        ) = abi.decode(
            data,
            (
                address,
                address,
                address,
                address,
                address,
                uint256,
                uint256,
                address,
                address,
                address,
                address,
                address,
                bool,
                string,
                address[]
            )
        );

        LendingCore(instance)
            .initialize(
                loanEvaluator,
                liquidationEngine,
                defaultAdmin,
                hookUpdater,
                initialHookReceiver,
                initialBeforeHookBitmap,
                initialAfterHookBitmap,
                poolLister,
                loanUpdater,
                liquidationUpdater,
                badDebtConfigurator,
                metadataConfigurator,
                initialSocialiseBadDebt,
                jsonPayload,
                initialPools
            );
    }
}
```

### src/factories/liquidation/DisabledLiquidationEngineFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";
import {DisabledLiquidationEngine} from "../../liquidation/DisabledLiquidationEngine.sol";

/// @title  DisabledLiquidationEngineFactory
/// @notice Specific Factory that clones and initializes `DisabledLiquidationEngine`.
contract DisabledLiquidationEngineFactory is CloneFactory {
    /// @notice Thrown when initialization data is provided for a stateless liquidation engine.
    error UnexpectedInitializationData();

    /// @param implementation `DisabledLiquidationEngine` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "DisabledLiquidationEngine1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    /// @dev `data` must be empty because `DisabledLiquidationEngine` has no configuration.
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        if (data.length != 0) revert UnexpectedInitializationData();

        DisabledLiquidationEngine(instance).initialize();
    }
}
```

### src/factories/liquidation/FullLiquidationEngineFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";
import {FullLiquidationEngine} from "../../liquidation/FullLiquidationEngine.sol";

/// @title  FullLiquidationEngineFactory
/// @notice Specific Factory that clones and initializes `FullLiquidationEngine`.
contract FullLiquidationEngineFactory is CloneFactory {
    /// @notice Thrown when initialization data is provided for a stateless liquidation engine.
    error UnexpectedInitializationData();

    /// @param implementation `FullLiquidationEngine` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "FullLiquidationEngine1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    /// @dev `data` must be empty because `FullLiquidationEngine` has no configuration.
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        if (data.length != 0) revert UnexpectedInitializationData();

        FullLiquidationEngine(instance).initialize();
    }
}
```

### src/factories/liquidation/TargetHealthLiquidationEngineFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";
import {TargetHealthLiquidationEngine} from "../../liquidation/TargetHealthLiquidationEngine.sol";

/// @title  TargetHealthLiquidationEngineFactory
/// @notice Specific Factory that clones and initializes `TargetHealthLiquidationEngine`.
contract TargetHealthLiquidationEngineFactory is CloneFactory {
    /// @param implementation `TargetHealthLiquidationEngine` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "TargetHealthLiquidationEngine1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address oracleUpdater,
            address liquidationConfigurator,
            address oracle,
            uint256 targetHealthFactor,
            uint256 bonusRampStartHealth,
            uint256 bonusRampEndHealth,
            uint256 minLeftoverValue,
            uint256 closeOutThreshold,
            TargetHealthLiquidationEngine.CollateralBonusConfig[] memory collateralBonusConfigs
        ) = abi.decode(
            data,
            (
                address,
                address,
                address,
                address,
                uint256,
                uint256,
                uint256,
                uint256,
                uint256,
                TargetHealthLiquidationEngine.CollateralBonusConfig[]
            )
        );

        TargetHealthLiquidationEngine(instance)
            .initialize(
                defaultAdmin,
                oracleUpdater,
                liquidationConfigurator,
                oracle,
                targetHealthFactor,
                bonusRampStartHealth,
                bonusRampEndHealth,
                minLeftoverValue,
                closeOutThreshold,
                collateralBonusConfigs
            );
    }
}
```

### src/factories/loan/FactorLoanEvaluatorFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";
import {FactorLoanEvaluator} from "../../loan/FactorLoanEvaluator.sol";

/// @title  FactorLoanEvaluatorFactory
/// @notice Specific Factory that clones and initializes `FactorLoanEvaluator`.
contract FactorLoanEvaluatorFactory is CloneFactory {
    /// @param implementation `FactorLoanEvaluator` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "FactorLoanEvaluator1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address oracleUpdater,
            address factorConfigurator,
            address oracle,
            uint256 minHealthFactor,
            FactorLoanEvaluator.PoolFactorConfig[] memory poolFactorConfigs
        ) = abi.decode(data, (address, address, address, address, uint256, FactorLoanEvaluator.PoolFactorConfig[]));

        FactorLoanEvaluator(instance)
            .initialize(defaultAdmin, oracleUpdater, factorConfigurator, oracle, minHealthFactor, poolFactorConfigs);
    }
}
```

### src/factories/loan/NoCollateralLoanEvaluatorFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";
import {NoCollateralLoanEvaluator} from "../../loan/NoCollateralLoanEvaluator.sol";

/// @title  NoCollateralLoanEvaluatorFactory
/// @notice Specific Factory that clones and initializes `NoCollateralLoanEvaluator`.
contract NoCollateralLoanEvaluatorFactory is CloneFactory {
    /// @notice Thrown when initialization data is provided for a stateless loan evaluator.
    error UnexpectedInitializationData();

    /// @param implementation `NoCollateralLoanEvaluator` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "NoCollateralLoanEvaluator1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    /// @dev `data` must be empty because `NoCollateralLoanEvaluator` has no configuration.
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        if (data.length != 0) revert UnexpectedInitializationData();

        NoCollateralLoanEvaluator(instance).initialize();
    }
}
```

### src/factories/oracle/node-manager/NodeManagerFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../abstract/CloneFactory.sol";
import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {NodeManager} from "../../../oracle/node-manager/NodeManager.sol";
import {NodeDefinition} from "../../../oracle/node-manager/lib/NodeDefinition.sol";

/// @title  NodeManagerFactory
/// @notice Specific Factory that clones and initializes `NodeManager`.
contract NodeManagerFactory is CloneFactory {
    /// @param implementation `NodeManager` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "NodeManager1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        NodeDefinition.Data[] memory nodes = abi.decode(data, (NodeDefinition.Data[]));

        NodeManager(instance).initialize(nodes);
    }
}
```

### src/factories/oracle/NodeOracleFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../abstract/CloneFactory.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";
import {NodeOracle} from "../../oracle/NodeOracle.sol";

/// @title  NodeOracleFactory
/// @notice Specific Factory that clones and initializes `NodeOracle`.
contract NodeOracleFactory is CloneFactory {
    /// @param implementation `NodeOracle` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "NodeOracle1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address defaultAdmin, address nodeUpdater, address nodeManager, NodeOracle.PoolNodeConfig[] memory poolNodes) =
            abi.decode(data, (address, address, address, NodeOracle.PoolNodeConfig[]));

        NodeOracle(instance).initialize(defaultAdmin, nodeUpdater, nodeManager, poolNodes);
    }
}
```

### src/factories/pool/BorrowablePoolFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {BorrowablePool} from "../../pool/BorrowablePool.sol";
import {CloneFactory} from "../abstract/CloneFactory.sol";

/// @title  BorrowablePoolFactory
/// @notice Specific Factory that clones and initializes `BorrowablePool`.
/// @dev    Every clone is initialized with `FEE_REGISTRY` rather than a fee registry taken from the encoded data, so a
///         pool deployed through this factory always reads its Onlend fee configuration from it.
contract BorrowablePoolFactory is CloneFactory {
    /// @notice Fee registry every clone is initialized with.
    address public immutable FEE_REGISTRY;

    /// @param implementation `BorrowablePool` Implementation every clone delegatecalls to
    /// @param feeRegistry    Fee registry every clone is initialized with
    constructor(address implementation, address feeRegistry) CloneFactory(implementation) {
        FEE_REGISTRY = feeRegistry;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "BorrowablePool1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address hookUpdater,
            address flashLoanConfigurator,
            address operatorFeeConfigurator,
            address initialHookReceiver,
            uint256 initialBeforeHookBitmap,
            uint256 initialAfterHookBitmap,
            address lendingCore,
            bool initialFlashLoansEnabled,
            IERC20Metadata asset,
            string memory name,
            string memory symbol,
            address debtToken,
            address operatorFeeRecipient
        ) = abi.decode(
            data,
            (
                address,
                address,
                address,
                address,
                address,
                uint256,
                uint256,
                address,
                bool,
                IERC20Metadata,
                string,
                string,
                address,
                address
            )
        );

        BorrowablePool(instance)
            .initialize(
                defaultAdmin,
                hookUpdater,
                flashLoanConfigurator,
                operatorFeeConfigurator,
                initialHookReceiver,
                initialBeforeHookBitmap,
                initialAfterHookBitmap,
                lendingCore,
                initialFlashLoansEnabled,
                asset,
                name,
                symbol,
                debtToken,
                FEE_REGISTRY,
                operatorFeeRecipient
            );
    }
}
```

### src/factories/pool/collateral/BorrowableCollateralTokenFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {BorrowableCollateralToken} from "../../../pool/collateral/BorrowableCollateralToken.sol";
import {CloneFactory} from "../../abstract/CloneFactory.sol";

/// @title  BorrowableCollateralTokenFactory
/// @notice Specific Factory that clones and initializes `BorrowableCollateralToken`.
contract BorrowableCollateralTokenFactory is CloneFactory {
    /// @param implementation `BorrowableCollateralToken` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "BorrowableCollateralToken1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address pool, string memory name, string memory symbol, uint8 decimals) =
            abi.decode(data, (address, string, string, uint8));

        BorrowableCollateralToken(instance).initialize(pool, name, symbol, decimals);
    }
}
```

### src/factories/pool/CollateralisableBorrowablePoolFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {CollateralisableBorrowablePool} from "../../pool/CollateralisableBorrowablePool.sol";
import {CloneFactory} from "../abstract/CloneFactory.sol";

/// @title  CollateralisableBorrowablePoolFactory
/// @notice Specific Factory that clones and initializes `CollateralisableBorrowablePool`.
/// @dev    Every clone is initialized with `FEE_REGISTRY` rather than a fee registry taken from the encoded data, so a
///         pool deployed through this factory always reads its Onlend fee configuration from it.
contract CollateralisableBorrowablePoolFactory is CloneFactory {
    /// @notice Fee registry every clone is initialized with.
    address public immutable FEE_REGISTRY;

    /// @param implementation `CollateralisableBorrowablePool` Implementation every clone delegatecalls to
    /// @param feeRegistry    Fee registry every clone is initialized with
    constructor(address implementation, address feeRegistry) CloneFactory(implementation) {
        FEE_REGISTRY = feeRegistry;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "CollateralisableBorrowablePool1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address hookUpdater,
            address flashLoanConfigurator,
            address operatorFeeConfigurator,
            address initialHookReceiver,
            uint256 initialBeforeHookBitmap,
            uint256 initialAfterHookBitmap,
            address lendingCore,
            bool initialFlashLoansEnabled,
            IERC20Metadata asset,
            string memory name,
            string memory symbol,
            address collateralToken,
            address debtToken,
            address operatorFeeRecipient
        ) = abi.decode(
            data,
            (
                address,
                address,
                address,
                address,
                address,
                uint256,
                uint256,
                address,
                bool,
                IERC20Metadata,
                string,
                string,
                address,
                address,
                address
            )
        );

        CollateralisableBorrowablePool(instance)
            .initialize(
                defaultAdmin,
                hookUpdater,
                flashLoanConfigurator,
                operatorFeeConfigurator,
                initialHookReceiver,
                initialBeforeHookBitmap,
                initialAfterHookBitmap,
                lendingCore,
                initialFlashLoansEnabled,
                asset,
                name,
                symbol,
                collateralToken,
                debtToken,
                FEE_REGISTRY,
                operatorFeeRecipient
            );
    }
}
```

### src/factories/pool/CollateralisablePoolFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {CollateralisablePool} from "../../pool/CollateralisablePool.sol";
import {CloneFactory} from "../abstract/CloneFactory.sol";

/// @title  CollateralisablePoolFactory
/// @notice Specific Factory that clones and initializes `CollateralisablePool`.
contract CollateralisablePoolFactory is CloneFactory {
    /// @param implementation `CollateralisablePool` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "CollateralisablePool1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address defaultAdmin,
            address hookUpdater,
            address flashLoanConfigurator,
            address initialHookReceiver,
            uint256 initialBeforeHookBitmap,
            uint256 initialAfterHookBitmap,
            address lendingCore,
            bool initialFlashLoansEnabled,
            IERC20Metadata asset,
            address collateralToken
        ) = abi.decode(
            data, (address, address, address, address, uint256, uint256, address, bool, IERC20Metadata, address)
        );

        CollateralisablePool(instance)
            .initialize(
                defaultAdmin,
                hookUpdater,
                flashLoanConfigurator,
                initialHookReceiver,
                initialBeforeHookBitmap,
                initialAfterHookBitmap,
                lendingCore,
                initialFlashLoansEnabled,
                asset,
                collateralToken
            );
    }
}
```

### src/factories/pool/collateral/ProtectedCollateralTokenFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {ProtectedCollateralToken} from "../../../pool/collateral/ProtectedCollateralToken.sol";
import {CloneFactory} from "../../abstract/CloneFactory.sol";

/// @title  ProtectedCollateralTokenFactory
/// @notice Specific Factory that clones and initializes `ProtectedCollateralToken`.
contract ProtectedCollateralTokenFactory is CloneFactory {
    /// @param implementation `ProtectedCollateralToken` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "ProtectedCollateralToken1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address pool, string memory name, string memory symbol, uint8 decimals) =
            abi.decode(data, (address, string, string, uint8));

        ProtectedCollateralToken(instance).initialize(pool, name, symbol, decimals);
    }
}
```

### src/factories/pool/debt/MultiInterestDebtTokenFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {MultiInterestDebtToken} from "../../../pool/debt/MultiInterestDebtToken.sol";
import {CloneFactory} from "../../abstract/CloneFactory.sol";

/// @title  MultiInterestDebtTokenFactory
/// @notice Specific Factory that clones and initializes `MultiInterestDebtToken`.
contract MultiInterestDebtTokenFactory is CloneFactory {
    /// @param implementation `MultiInterestDebtToken` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "MultiInterestDebtToken1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address pool,
            string memory name,
            string memory symbol,
            uint8 decimals,
            address defaultAdmin,
            address irmUpdater,
            address[] memory irmIds
        ) = abi.decode(data, (address, string, string, uint8, address, address, address[]));

        MultiInterestDebtToken(instance).initialize(pool, name, symbol, decimals, defaultAdmin, irmUpdater, irmIds);
    }
}
```

### src/factories/pool/irm/ComposedIRMFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {ComposedIRM} from "../../../pool/irm/ComposedIRM.sol";
import {CloneFactory} from "../../abstract/CloneFactory.sol";

/// @title  ComposedIRMFactory
/// @notice Specific Factory that clones and initializes `ComposedIRM`.
contract ComposedIRMFactory is CloneFactory {
    /// @param implementation `ComposedIRM` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "ComposedIRM1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (
            address borrowRateCaller,
            ComposedIRM.BorrowRateType borrowRateType,
            bytes memory borrowRateParams,
            ComposedIRM.RetentionRateType retentionRateType,
            bytes memory retentionRateParams,
            ComposedIRM.ConditionType conditionType,
            bytes memory conditionParams,
            address defaultAdmin,
            address borrowRateUpdater,
            address retentionRateUpdater,
            address conditionUpdater
        ) = abi.decode(
            data,
            (
                address,
                ComposedIRM.BorrowRateType,
                bytes,
                ComposedIRM.RetentionRateType,
                bytes,
                ComposedIRM.ConditionType,
                bytes,
                address,
                address,
                address,
                address
            )
        );

        ComposedIRM(instance)
            .initialize(
                borrowRateCaller,
                borrowRateType,
                borrowRateParams,
                retentionRateType,
                retentionRateParams,
                conditionType,
                conditionParams,
                defaultAdmin,
                borrowRateUpdater,
                retentionRateUpdater,
                conditionUpdater
            );
    }
}
```

### src/factories/pool/irm/modules/borrow-rate/AdaptiveCurveBorrowRateFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../../../abstract/CloneFactory.sol";
import {IVersioned} from "../../../../../interfaces/IVersioned.sol";
import {AdaptiveCurveBorrowRate} from "../../../../../pool/irm/modules/borrow-rate/AdaptiveCurveBorrowRate.sol";

/// @title  AdaptiveCurveBorrowRateFactory
/// @notice Specific Factory that clones and initializes `AdaptiveCurveBorrowRate`.
contract AdaptiveCurveBorrowRateFactory is CloneFactory {
    /// @param implementation `AdaptiveCurveBorrowRate` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "AdaptiveCurveBorrowRate1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        address borrowRateCaller = abi.decode(data, (address));

        AdaptiveCurveBorrowRate(instance).initialize(borrowRateCaller);
    }
}
```

### src/factories/pool/irm/modules/condition/WhitelistConditionFactory.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {CloneFactory} from "../../../../abstract/CloneFactory.sol";
import {Whitelistable} from "../../../../../whitelist/abstract/Whitelistable.sol";
import {IVersioned} from "../../../../../interfaces/IVersioned.sol";
import {WhitelistCondition} from "../../../../../pool/irm/modules/condition/WhitelistCondition.sol";

/// @title  WhitelistConditionFactory
/// @notice Specific Factory that clones and initializes `WhitelistCondition`.
contract WhitelistConditionFactory is CloneFactory {
    /// @param implementation `WhitelistCondition` Implementation every clone delegatecalls to
    constructor(address implementation) CloneFactory(implementation) {}

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "WhitelistCondition1.0.0Factory";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CloneFactory
    function _initialize(address instance, bytes calldata data) internal override(CloneFactory) {
        (address defaultAdmin, address whitelistConfigurator, Whitelistable.WhitelistUpdate[] memory updates) =
            abi.decode(data, (address, address, Whitelistable.WhitelistUpdate[]));

        WhitelistCondition(instance).initialize(defaultAdmin, whitelistConfigurator, updates);
    }
}
```

### src/hooks/abstract/Hookable.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

import {IHookReceiver, Phase} from "../interfaces/IHookReceiver.sol";

/// @title Hookable
/// @notice Abstract contract that lets inheriting contracts configure and fire hooks.
/// @dev Provides an internal initializer for EIP-1167-compatible inheriting contracts.
abstract contract Hookable is AccessControlEnumerableUpgradeable {
    /// @notice Role allowed to configure hook receiver and hook bitmaps.
    bytes32 public constant HOOK_UPDATER_ROLE = keccak256("HOOK_UPDATER_ROLE");

    IHookReceiver private _hookReceiver;
    uint256 private _beforeHookBitmap;
    uint256 private _afterHookBitmap;

    /// @notice Emitted when the hook receiver is updated.
    /// @param oldHookReceiver Previous hook receiver address.
    /// @param newHookReceiver New hook receiver address.
    event HookReceiverSet(address indexed oldHookReceiver, address indexed newHookReceiver);
    /// @notice Emitted when hook bitmaps are updated.
    /// @param oldBeforeBitmap Previous before-hook bitmap.
    /// @param oldAfterBitmap Previous after-hook bitmap.
    /// @param newBeforeBitmap New before-hook bitmap.
    /// @param newAfterBitmap New after-hook bitmap.
    event HookBitmapsSet(
        uint256 oldBeforeBitmap, uint256 oldAfterBitmap, uint256 newBeforeBitmap, uint256 newAfterBitmap
    );

    /// @notice Reverts when a hook receiver does not support `IHookReceiver`.
    /// @param hookReceiver Invalid hook receiver address.
    error InvalidHookReceiver(address hookReceiver);

    /// @notice Initializes Hookable state for an inheriting contract.
    /// @dev Must be called from the inheriting contract's initializer, which is also responsible for initializing
    ///      access control and granting `DEFAULT_ADMIN_ROLE`.
    /// @param hookUpdater Initial hook updater role member.
    /// @param initialHookReceiver Initial hook receiver, or the zero address to disable hooks.
    /// @param initialBeforeHookBitmap Initial before-hook bitmap.
    /// @param initialAfterHookBitmap Initial after-hook bitmap.
    function _initializeHookable(
        address hookUpdater,
        address initialHookReceiver,
        uint256 initialBeforeHookBitmap,
        uint256 initialAfterHookBitmap
    ) internal onlyInitializing {
        if (hookUpdater != address(0)) _grantRole(HOOK_UPDATER_ROLE, hookUpdater);

        _setHookReceiver(initialHookReceiver);
        _setHookBitmaps(initialBeforeHookBitmap, initialAfterHookBitmap);
    }

    /// @notice Sets the hook receiver.
    /// @dev Set to the zero address to disable hook calls.
    /// @param newHookReceiver New hook receiver.
    function setHookReceiver(address newHookReceiver) external onlyRole(HOOK_UPDATER_ROLE) {
        _setHookReceiver(newHookReceiver);
    }

    /// @notice Sets before-hook and after-hook bitmaps.
    /// @dev A hook fires when the bit for its action identifier is enabled.
    /// @param beforeBitmap Bitmap for before hooks.
    /// @param afterBitmap Bitmap for after hooks.
    function setHookBitmaps(uint256 beforeBitmap, uint256 afterBitmap) external onlyRole(HOOK_UPDATER_ROLE) {
        _setHookBitmaps(beforeBitmap, afterBitmap);
    }

    /// @notice Returns the configured hook receiver address.
    /// @return Configured hook receiver address.
    function hookReceiver() external view returns (address) {
        return address(_hookReceiver);
    }

    /// @notice Returns the configured before-hook and after-hook bitmaps.
    /// @return beforeBitmap Bitmap for before hooks.
    /// @return afterBitmap Bitmap for after hooks.
    function hookBitmaps() external view returns (uint256 beforeBitmap, uint256 afterBitmap) {
        return (_beforeHookBitmap, _afterHookBitmap);
    }

    function _setHookReceiver(address newHookReceiver) internal {
        if (
            newHookReceiver != address(0)
                && !ERC165Checker.supportsInterface(newHookReceiver, type(IHookReceiver).interfaceId)
        ) revert InvalidHookReceiver(newHookReceiver);

        address oldHookReceiver = address(_hookReceiver);
        _hookReceiver = IHookReceiver(newHookReceiver);
        emit HookReceiverSet(oldHookReceiver, newHookReceiver);
    }

    function _setHookBitmaps(uint256 beforeBitmap, uint256 afterBitmap) internal {
        uint256 oldBeforeBitmap = _beforeHookBitmap;
        uint256 oldAfterBitmap = _afterHookBitmap;

        _beforeHookBitmap = beforeBitmap;
        _afterHookBitmap = afterBitmap;
        emit HookBitmapsSet(oldBeforeBitmap, oldAfterBitmap, beforeBitmap, afterBitmap);
    }

    /// @notice Fires a hook when a receiver is configured and the action bit is enabled.
    /// @param phase Hook execution phase.
    /// @param action Hook action identifier.
    /// @param data Encoded hook payload.
    function _fireHook(Phase phase, uint8 action, bytes memory data) internal {
        if (address(_hookReceiver) == address(0)) return;

        uint256 bitmap = phase == Phase.BEFORE ? _beforeHookBitmap : _afterHookBitmap;
        if ((bitmap & (uint256(1) << action)) == 0) return;

        _hookReceiver.onHook(address(this), phase, action, data);
    }
}
```

### src/hooks/modules/abstract/CapsHookReceiver.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {IPool} from "../../../pool/interfaces/IPool.sol";
import {IHookReceiver, Phase} from "../../interfaces/IHookReceiver.sol";
import {ActionLib} from "../../lib/ActionLib.sol";

/// @title CapsHookReceiver
/// @notice Enforces configurable aggregate caps for each pool.
/// @dev Caps are checked against the pool's aggregate totals after the action, read from the pool and denominated in
///      its underlying asset. `_value()` converts them into the denomination enforced by the concrete receiver.
///      Provides an internal initializer for EIP-1167-compatible inheriting contracts.
abstract contract CapsHookReceiver is IHookReceiver, AccessControlEnumerableUpgradeable {
    /// @notice Aggregate pool exposure categories that can be capped.
    /// @dev Supply represents accounted assets, Collateral represents outstanding collateral positions, and Borrow
    ///      represents outstanding debt.
    enum CapType {
        Supply,
        Collateral,
        Borrow
    }

    /// @notice Cap configuration for one pool exposure category.
    /// @param isAdded Whether the cap exists. Kept separately because zero is a valid limit.
    /// @param limit Maximum exposure in the concrete receiver's denomination.
    struct CapConfig {
        bool isAdded;
        uint256 limit;
    }

    /// @notice Initial cap configuration for a pool exposure category.
    /// @param pool Pool whose exposure is capped.
    /// @param capType Exposure category to cap.
    /// @param limit Maximum exposure in the receiver's denomination.
    struct PoolCapConfig {
        address pool;
        CapType capType;
        uint256 limit;
    }

    /// @notice Role allowed to configure caps.
    bytes32 public constant CAPS_CONFIG_ROLE = keccak256("CAPS_CONFIG_ROLE");

    mapping(address pool => mapping(CapType capType => CapConfig config)) private _caps;

    /// @notice Emitted when a cap is added.
    /// @param pool Pool whose exposure is capped.
    /// @param capType Exposure category capped.
    /// @param limit Maximum exposure in the receiver's denomination.
    event CapAdded(address indexed pool, CapType indexed capType, uint256 limit);
    /// @notice Emitted when a cap limit is updated.
    /// @param pool Pool whose cap is updated.
    /// @param capType Exposure category updated.
    /// @param limit New maximum exposure in the receiver's denomination.
    event CapUpdated(address indexed pool, CapType indexed capType, uint256 limit);
    /// @notice Emitted when a cap is removed.
    /// @param pool Pool whose cap is removed.
    /// @param capType Exposure category removed.
    event CapRemoved(address indexed pool, CapType indexed capType);

    /// @notice Reverts when adding a cap that already exists.
    /// @param pool Pool with the existing cap.
    /// @param capType Exposure category whose cap already exists.
    error CapAlreadyAdded(address pool, CapType capType);
    /// @notice Reverts when the post-operation exposure exceeds its configured cap.
    /// @param pool Pool whose exposure exceeded the cap.
    /// @param capType Exposure category whose cap was exceeded.
    /// @param limit Configured maximum exposure.
    /// @param attemptedUsage Post-operation exposure in the receiver's denomination.
    error CapExceeded(address pool, CapType capType, uint256 limit, uint256 attemptedUsage);
    /// @notice Reverts when updating or removing a cap that does not exist.
    /// @param pool Pool without the requested cap.
    /// @param capType Exposure category whose cap does not exist.
    error CapNotFound(address pool, CapType capType);
    /// @notice Reverts when the hook action cannot increase a supported exposure category.
    /// @param action Unsupported hook action identifier.
    error UnsupportedAction(uint8 action);
    /// @notice Reverts when a hook is called before an operation.
    /// @param phase Unsupported hook phase.
    error UnsupportedPhase(Phase phase);

    /// @notice Initializes cap configuration role members for an inheriting receiver.
    /// @dev Must be called from the concrete receiver's initializer, which is also responsible for initializing access
    ///      control and granting `DEFAULT_ADMIN_ROLE`.
    /// @param capsConfigurator Initial cap configurator role member.
    /// @param initialCaps Initial pool cap configurations.
    function _initializeCapsHookReceiver(address capsConfigurator, PoolCapConfig[] calldata initialCaps)
        internal
        onlyInitializing
    {
        if (capsConfigurator != address(0)) _grantRole(CAPS_CONFIG_ROLE, capsConfigurator);

        for (uint256 i; i < initialCaps.length; ++i) {
            PoolCapConfig calldata config = initialCaps[i];
            _addCap(config.pool, config.capType, config.limit);
        }
    }

    /// @notice Adds a cap for a pool exposure category.
    /// @dev The limit may be set below the current exposure. Subsequent exposure-increasing actions revert until the
    ///      exposure falls within the limit.
    /// @param pool Pool whose exposure is capped.
    /// @param capType Exposure category to cap.
    /// @param limit Maximum exposure in the concrete receiver's denomination.
    function addCap(address pool, CapType capType, uint256 limit) external onlyRole(CAPS_CONFIG_ROLE) {
        _addCap(pool, capType, limit);
    }

    /// @notice Updates an existing cap limit.
    /// @dev The limit may be set below the current exposure. Subsequent exposure-increasing actions revert until the
    ///      exposure falls within the limit.
    /// @param pool Pool whose cap is updated.
    /// @param capType Exposure category to update.
    /// @param newLimit New maximum exposure in the concrete receiver's denomination.
    function updateCap(address pool, CapType capType, uint256 newLimit) external onlyRole(CAPS_CONFIG_ROLE) {
        _requireCapAdded(pool, capType);

        _caps[pool][capType].limit = newLimit;

        emit CapUpdated(pool, capType, newLimit);
    }

    /// @notice Removes an existing cap.
    /// @param pool Pool whose cap is removed.
    /// @param capType Exposure category to remove.
    function removeCap(address pool, CapType capType) external onlyRole(CAPS_CONFIG_ROLE) {
        _requireCapAdded(pool, capType);

        delete _caps[pool][capType];

        emit CapRemoved(pool, capType);
    }

    /// @notice Returns the cap configuration for a pool exposure category.
    /// @param pool Pool to query.
    /// @param capType Exposure category to query.
    /// @return config Cap configuration; `isAdded` is false when no cap exists.
    function getCap(address pool, CapType capType) external view returns (CapConfig memory config) {
        return _caps[pool][capType];
    }

    /// @inheritdoc IHookReceiver
    /// @dev Accepts only AFTER hooks for pool actions that can increase a supported aggregate exposure. This is
    ///      intentionally callable by anyone because it does not modify state.
    function onHook(address hookSource, Phase phase, uint8 action, bytes calldata) external view override {
        if (phase != Phase.AFTER) revert UnsupportedPhase(phase);

        if (action == ActionLib.POOL_DEPOSIT || action == ActionLib.POOL_MINT) {
            _requireWithinCap(hookSource, CapType.Supply);
        } else if (action == ActionLib.POOL_BORROW) {
            _requireWithinCap(hookSource, CapType.Borrow);
        } else if (action == ActionLib.POOL_DEPOSIT_COLLATERAL) {
            _requireWithinCap(hookSource, CapType.Supply);
            _requireWithinCap(hookSource, CapType.Collateral);
        } else {
            revert UnsupportedAction(action);
        }
    }

    /// @notice Returns whether a cap exists for a pool exposure category.
    /// @param pool Pool to query.
    /// @param capType Exposure category to query.
    /// @return True when the cap exists.
    function isCapAdded(address pool, CapType capType) public view returns (bool) {
        return _caps[pool][capType].isAdded;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(IHookReceiver).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    function _addCap(address pool, CapType capType, uint256 limit) internal {
        if (isCapAdded(pool, capType)) revert CapAlreadyAdded(pool, capType);

        _caps[pool][capType] = CapConfig({isAdded: true, limit: limit});

        emit CapAdded(pool, capType, limit);
    }

    /// @notice Converts an underlying-denominated amount into the concrete receiver's cap denomination.
    /// @param pool Pool associated with the amount.
    /// @param amount Amount in the pool's underlying asset units.
    /// @return Converted value in the concrete receiver's cap denomination.
    function _value(IPool pool, uint256 amount) internal view virtual returns (uint256);

    function _requireCapAdded(address pool, CapType capType) internal view {
        if (!isCapAdded(pool, capType)) revert CapNotFound(pool, capType);
    }

    function _requireWithinCap(address pool, CapType capType) private view {
        CapConfig storage config = _caps[pool][capType];
        if (!config.isAdded) return;

        uint256 attemptedUsage = _value(IPool(pool), _total(IPool(pool), capType));
        if (attemptedUsage > config.limit) revert CapExceeded(pool, capType, config.limit, attemptedUsage);
    }

    function _total(IPool pool, CapType capType) private view returns (uint256) {
        if (capType == CapType.Supply) return pool.totalAssets();
        if (capType == CapType.Collateral) return pool.totalCollateral();
        return pool.totalDebt();
    }
}
```

### src/hooks/modules/NominalCapsHookReceiver.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {IPool} from "../../pool/interfaces/IPool.sol";
import {CapsHookReceiver} from "./abstract/CapsHookReceiver.sol";

/// @title NominalCapsHookReceiver
/// @notice Enforces aggregate pool caps denominated in underlying asset units.
/// @dev Applies post-action amounts without performing a valuation conversion.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract NominalCapsHookReceiver is CapsHookReceiver {
    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a nominal caps receiver clone.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param capsConfigurator Initial caps configurator role member.
    /// @param initialCaps Initial pool cap configurations.
    function initialize(address defaultAdmin, address capsConfigurator, PoolCapConfig[] calldata initialCaps)
        external
        initializer
    {
        __AccessControlEnumerable_init();
        _initializeCapsHookReceiver(capsConfigurator, initialCaps);

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure override returns (string memory name_) {
        return "NominalCapsHookReceiver";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure override returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc CapsHookReceiver
    function _value(IPool, uint256 amount) internal pure override returns (uint256) {
        return amount;
    }
}
```

### src/hooks/modules/PauseHookReceiver.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {IHookReceiver, Phase} from "../interfaces/IHookReceiver.sol";

/// @title PauseHookReceiver
/// @notice Hook receiver that rejects actions paused for the hook source that fired them.
/// @dev Paused actions are kept as a bitmap per hook source, with each action identifier as its bit position. Actions
///      paused under `ALL_SOURCES` are paused for every hook source. Every action can be paused, including those that
///      reduce risk, since the issue being contained may sit in any action's path. Pausing and unpausing are separate
///      roles, so that pausing can be held by a key that responds quickly and unpausing by one with more oversight.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract PauseHookReceiver is IHookReceiver, AccessControlEnumerableUpgradeable {
    /// @notice Role allowed to pause actions.
    bytes32 public constant PAUSE_CONFIG_ROLE = keccak256("PAUSE_CONFIG_ROLE");
    /// @notice Role allowed to unpause actions.
    bytes32 public constant UNPAUSE_CONFIG_ROLE = keccak256("UNPAUSE_CONFIG_ROLE");

    /// @notice Hook source under which paused actions are paused for every hook source.
    address public constant ALL_SOURCES = address(0);

    mapping(address hookSource => uint256 pausedActions) private _pausedActions;

    /// @notice Emitted when actions are paused for a hook source.
    /// @param hookSource Hook source whose actions are paused, or `ALL_SOURCES`.
    /// @param actions Bitmap of the actions paused.
    event ActionsPaused(address indexed hookSource, uint256 actions);
    /// @notice Emitted when actions are unpaused for a hook source.
    /// @param hookSource Hook source whose actions are unpaused, or `ALL_SOURCES`.
    /// @param actions Bitmap of the actions unpaused.
    event ActionsUnpaused(address indexed hookSource, uint256 actions);

    /// @notice Reverts when a hook is called after an operation.
    /// @param phase Unsupported hook phase.
    error UnsupportedPhase(Phase phase);
    /// @notice Reverts when the hook action is paused for its hook source.
    /// @param hookSource Hook source that fired the hook.
    /// @param action Paused hook action identifier.
    error ActionPaused(address hookSource, uint8 action);

    /// @notice Locks the Implementation so it can never be initialised or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initialises a clone with role members.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param pauseConfigurators Initial pause configurator role members. Use an empty array for no initial members.
    /// @param unpauseConfigurator Initial unpause configurator role member.
    function initialize(address defaultAdmin, address[] calldata pauseConfigurators, address unpauseConfigurator)
        external
        initializer
    {
        __AccessControlEnumerable_init();

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        for (uint256 i = 0; i < pauseConfigurators.length; i++) {
            _grantRole(PAUSE_CONFIG_ROLE, pauseConfigurators[i]);
        }
        if (unpauseConfigurator != address(0)) _grantRole(UNPAUSE_CONFIG_ROLE, unpauseConfigurator);
    }

    /// @notice Pauses actions for a hook source.
    /// @dev Actions already paused stay paused, so that overlapping pauses never revert.
    /// @param hookSource Hook source whose actions to pause, or `ALL_SOURCES` to pause them for every hook source.
    /// @param actions Bitmap of the actions to pause.
    function pause(address hookSource, uint256 actions) external onlyRole(PAUSE_CONFIG_ROLE) {
        _pausedActions[hookSource] |= actions;

        emit ActionsPaused(hookSource, actions);
    }

    /// @notice Unpauses actions for a hook source.
    /// @dev Actions not paused stay unpaused, so that overlapping unpauses never revert. Unpausing under `ALL_SOURCES`
    ///      leaves actions paused under a specific hook source paused, and vice versa.
    /// @param hookSource Hook source whose actions to unpause, or `ALL_SOURCES`.
    /// @param actions Bitmap of the actions to unpause.
    function unpause(address hookSource, uint256 actions) external onlyRole(UNPAUSE_CONFIG_ROLE) {
        _pausedActions[hookSource] &= ~actions;

        emit ActionsUnpaused(hookSource, actions);
    }

    /// @inheritdoc IHookReceiver
    /// @dev Accepts only BEFORE hooks, so that a paused action reverts before it does any work. This is intentionally
    ///      callable by anyone because it does not modify state.
    function onHook(address hookSource, Phase phase, uint8 action, bytes calldata) external view override {
        if (phase != Phase.BEFORE) revert UnsupportedPhase(phase);
        if (isPaused(hookSource, action)) revert ActionPaused(hookSource, action);
    }

    /// @notice Returns the actions paused under a hook source.
    /// @dev Excludes actions paused under `ALL_SOURCES`, unless `hookSource` is `ALL_SOURCES`.
    /// @param hookSource Hook source to query, or `ALL_SOURCES`.
    /// @return Bitmap of the actions paused under `hookSource`.
    function getPausedActions(address hookSource) external view returns (uint256) {
        return _pausedActions[hookSource];
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "PauseHookReceiver";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @notice Returns whether an action is paused for a hook source, either under it or under `ALL_SOURCES`.
    /// @param hookSource Hook source to query.
    /// @param action Hook action identifier to query.
    /// @return True when the action is paused.
    function isPaused(address hookSource, uint8 action) public view returns (bool) {
        uint256 pausedActions = _pausedActions[ALL_SOURCES] | _pausedActions[hookSource];
        return (pausedActions & (uint256(1) << action)) != 0;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(IHookReceiver).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }
}
```

### src/hooks/modules/UsdCapsHookReceiver.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {OracleConsumer} from "../../oracle-consumer/abstract/OracleConsumer.sol";
import {IPool} from "../../pool/interfaces/IPool.sol";
import {CapsHookReceiver} from "./abstract/CapsHookReceiver.sol";

/// @title UsdCapsHookReceiver
/// @notice Enforces aggregate pool caps denominated in USD.
/// @dev Converts post-action underlying amounts using the configured oracle and rounds values up.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract UsdCapsHookReceiver is CapsHookReceiver, OracleConsumer {
    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a USD caps receiver clone.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param capsConfigurator Initial caps configurator role member.
    /// @param oracleUpdater Initial oracle updater role member.
    /// @param oracle_ Initial oracle.
    /// @param initialCaps Initial pool cap configurations.
    function initialize(
        address defaultAdmin,
        address capsConfigurator,
        address oracleUpdater,
        address oracle_,
        PoolCapConfig[] calldata initialCaps
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializeCapsHookReceiver(capsConfigurator, initialCaps);
        _initializeOracleConsumer(oracleUpdater, oracle_);

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure override returns (string memory name_) {
        return "UsdCapsHookReceiver";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure override returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(CapsHookReceiver, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }

    /// @inheritdoc CapsHookReceiver
    function _value(IPool pool, uint256 amount) internal view override returns (uint256) {
        return _oracleValue(pool, amount, Math.Rounding.Ceil);
    }
}
```

### src/hooks/modules/WhitelistHookReceiver.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {IHookReceiver, Phase} from "../interfaces/IHookReceiver.sol";
import {ActionLib} from "../lib/ActionLib.sol";
import {Whitelistable} from "../../whitelist/abstract/Whitelistable.sol";

/// @title WhitelistHookReceiver
/// @notice Hook receiver that only lets whitelisted accounts take on a position in a pool.
/// @dev Each supported action checks the party that takes on a position: the account that deposits, mints, deposits
///      collateral or borrows, the recipient of a share transfer, and the receiver of seized collateral. Funds leaving
///      a pool are not checked, since a whitelisted account could forward them on regardless. Actions that only reduce
///      risk or maintain a pool take on no position, so are unsupported and an account removed from the whitelist can
///      still repay.
///
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract WhitelistHookReceiver is IHookReceiver, Whitelistable {
    uint256 private constant ABI_WORD_SIZE = 32;
    uint256 private constant ACCOUNT_POSITION = 0;
    uint256 private constant COUNTERPARTY_POSITION = 1;

    /// @notice Reverts when hook data is too short to contain the account to check.
    error InvalidHookData();
    /// @notice Reverts when a hook is called after an operation.
    /// @param phase Unsupported hook phase.
    error UnsupportedPhase(Phase phase);
    /// @notice Reverts when the hook action is not one this receiver checks.
    /// @param action Unsupported hook action identifier.
    error UnsupportedAction(uint8 action);

    /// @notice Locks the Implementation so it can never be initialised or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initialises a clone with role members and whitelisted accounts.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param whitelistConfigurator Initial whitelist configurator role member.
    /// @param updates Initial whitelist updates to apply.
    function initialize(address defaultAdmin, address whitelistConfigurator, WhitelistUpdate[] calldata updates)
        external
        initializer
    {
        __AccessControlEnumerable_init();
        _initializeWhitelistable(whitelistConfigurator, updates);

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
    }

    /// @inheritdoc IHookReceiver
    /// @dev Accepts only BEFORE hooks, so that an action by an account not whitelisted reverts before it does any work.
    ///      This is intentionally callable by anyone because it does not modify state.
    function onHook(address, Phase phase, uint8 action, bytes calldata data) external view override {
        if (phase != Phase.BEFORE) revert UnsupportedPhase(phase);

        if (
            action == ActionLib.LC_DEPOSIT_COLLATERAL || action == ActionLib.LC_BORROW
                || action == ActionLib.POOL_DEPOSIT_COLLATERAL || action == ActionLib.POOL_BORROW
                || action == ActionLib.POOL_DEPOSIT || action == ActionLib.POOL_MINT
        ) {
            _checkWhitelistedAt(data, ACCOUNT_POSITION);
        } else if (
            action == ActionLib.LC_LIQUIDATE || action == ActionLib.POOL_SEIZE_COLLATERAL
                || action == ActionLib.POOL_TRANSFER
        ) {
            _checkWhitelistedAt(data, COUNTERPARTY_POSITION);
        } else {
            revert UnsupportedAction(action);
        }
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "WhitelistHookReceiver";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(IHookReceiver).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    function _checkWhitelistedAt(bytes calldata data, uint256 position) private view {
        uint256 start = position * ABI_WORD_SIZE;
        uint256 end = start + ABI_WORD_SIZE;
        if (data.length < end) revert InvalidHookData();

        _checkWhitelisted(abi.decode(data[start:end], (address)));
    }
}
```

### src/hooks/MultiHookReceiver.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {IHookReceiver, Phase} from "./interfaces/IHookReceiver.sol";

/// @title MultiHookReceiver
/// @notice Dispatches hook callbacks to multiple hook receivers for each phase and action.
/// @dev Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract MultiHookReceiver is IHookReceiver, AccessControlEnumerableUpgradeable {
    /// @notice Hook receiver configuration for a phase and action.
    /// @param phase Hook execution phase.
    /// @param action Hook action identifier.
    /// @param hookReceivers New hook receiver list, replacing any previously configured receivers.
    struct HookReceiverConfig {
        Phase phase;
        uint8 action;
        address[] hookReceivers;
    }

    /// @notice Role allowed to update configured hook receivers.
    bytes32 public constant HOOK_RECEIVERS_UPDATER_ROLE = keccak256("HOOK_RECEIVERS_UPDATER_ROLE");
    /// @notice Role allowed to call hooks through this receiver.
    bytes32 public constant HOOK_CALLER_ROLE = keccak256("HOOK_CALLER_ROLE");

    mapping(Phase phase => mapping(uint8 action => address[] hookReceivers)) private _hookReceivers;

    /// @notice Emitted when hook receivers are updated for a phase and action.
    /// @param phase Hook execution phase.
    /// @param action Hook action identifier.
    /// @param hookReceivers New hook receiver list.
    event HookReceiversSet(Phase indexed phase, uint8 indexed action, address[] hookReceivers);

    /// @notice Reverts when a hook receiver does not support `IHookReceiver`.
    /// @param hookReceiver Invalid hook receiver address.
    error InvalidHookReceiver(address hookReceiver);

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with role members and hook receiver configs.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param hookReceiversUpdater Initial hook receivers updater role member.
    /// @param hookCallers Initial hook caller role members. Use an empty array for no initial members.
    /// @param configs Initial hook receiver configs to apply.
    function initialize(
        address defaultAdmin,
        address hookReceiversUpdater,
        address[] calldata hookCallers,
        HookReceiverConfig[] calldata configs
    ) external initializer {
        __AccessControlEnumerable_init();

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (hookReceiversUpdater != address(0)) _grantRole(HOOK_RECEIVERS_UPDATER_ROLE, hookReceiversUpdater);
        for (uint256 i = 0; i < hookCallers.length; i++) {
            _grantRole(HOOK_CALLER_ROLE, hookCallers[i]);
        }

        _setHookReceivers(configs);
    }

    /// @notice Sets hook receivers for multiple phase and action pairs.
    /// @dev Replaces the full receiver list for each config. Use an empty array to clear configured receivers. Reverts
    ///      atomically if any config contains an invalid receiver. If multiple configs target the same phase and
    ///      action, the last config takes effect. Does not enforce receiver count, receiver gas cost, or duplicate
    ///      receivers, and does not detect cycles. The hook receivers updater is responsible for configuring receiver
    ///      lists that keep hook execution within gas limits and contain no cycles.
    /// @param configs Hook receiver configs to apply.
    function setHookReceivers(HookReceiverConfig[] calldata configs) external onlyRole(HOOK_RECEIVERS_UPDATER_ROLE) {
        _setHookReceivers(configs);
    }

    /// @inheritdoc IHookReceiver
    /// @dev Calls configured receivers in order. If any receiver reverts, the full hook call reverts. Callers with
    ///      `HOOK_CALLER_ROLE` are trusted to provide the correct `hookSource`, which is forwarded unchanged and may
    ///      differ from `msg.sender` to support nested `MultiHookReceiver` calls. Gas usage grows with the number and
    ///      complexity of configured receivers.
    function onHook(address hookSource, Phase phase, uint8 action, bytes calldata data)
        external
        override
        onlyRole(HOOK_CALLER_ROLE)
    {
        address[] memory hookReceivers = _hookReceivers[phase][action];

        for (uint256 i = 0; i < hookReceivers.length; i++) {
            IHookReceiver(hookReceivers[i]).onHook(hookSource, phase, action, data);
        }
    }

    /// @notice Returns hook receivers configured for a phase and action.
    /// @param phase Hook execution phase.
    /// @param action Hook action identifier.
    /// @return Hook receiver list.
    function getHookReceivers(Phase phase, uint8 action) external view returns (address[] memory) {
        return _hookReceivers[phase][action];
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "MultiHookReceiver";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(IHookReceiver).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    function _setHookReceivers(HookReceiverConfig[] calldata configs) private {
        for (uint256 i = 0; i < configs.length; i++) {
            Phase phase = configs[i].phase;
            uint8 action = configs[i].action;
            address[] calldata hookReceivers = configs[i].hookReceivers;

            for (uint256 j = 0; j < hookReceivers.length; j++) {
                if (!ERC165Checker.supportsInterface(hookReceivers[j], type(IHookReceiver).interfaceId)) {
                    revert InvalidHookReceiver(hookReceivers[j]);
                }
            }

            _hookReceivers[phase][action] = hookReceivers;
            emit HookReceiversSet(phase, action, hookReceivers);
        }
    }
}
```

### src/lending-core/LendingCore.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {EnumerableMap} from "@openzeppelin/contracts/utils/structs/EnumerableMap.sol";

import {Authorisable} from "../authorisation/abstract/Authorisable.sol";
import {IVersioned} from "../interfaces/IVersioned.sol";
import {Phase} from "../hooks/interfaces/IHookReceiver.sol";
import {Hookable} from "../hooks/abstract/Hookable.sol";
import {ActionLib} from "../hooks/lib/ActionLib.sol";
import {LoanPositionLib} from "../lib/LoanPositionLib.sol";
import {ILiquidationEngine} from "../liquidation/interfaces/ILiquidationEngine.sol";
import {ILoanEvaluator} from "../loan/interfaces/ILoanEvaluator.sol";
import {IPool} from "../pool/interfaces/IPool.sol";
import {ILendingCore} from "./interfaces/ILendingCore.sol";

/// @title LendingCore
/// @notice Manages the pool listing and routes user actions to the listed pools. See {ILendingCore}.
/// @dev Enforces loan health through the configured loan evaluator and delegates liquidation math to the configured
///      liquidation engine. Fires before/after hooks around each user action.
///
///      Checks loan health only after `withdrawCollateral` and `borrow`, so it assumes a loan evaluator under which
///      depositing collateral or repaying debt never lowers a loan's health. It is also why `depositCollateral` and
///      `repay` need no authorisation from `onBehalfOf`.
///
///      User actions are non-reentrant, since `borrow` and `withdrawCollateral` pay out before checking loan health.
///      The guard uses transient storage, so LendingCore only works on networks where EIP-1153 is available.
///
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract LendingCore is ILendingCore, Hookable, Authorisable, ReentrancyGuardTransient {
    using EnumerableMap for EnumerableMap.AddressToUintMap;
    using LoanPositionLib for LoanPosition[];

    /// @notice Lifecycle status of a listed pool.
    /// @dev ACTIVE pools accept new positions; DEPRECATED pools remain listed but are wound down.
    enum PoolStatus {
        NONE,
        ACTIVE,
        DEPRECATED
    }

    /// @notice A listed pool paired with its status.
    /// @param pool The pool address.
    /// @param status The pool's `PoolStatus`.
    struct PoolInfo {
        address pool;
        PoolStatus status;
    }

    /// @notice Role allowed to add new pools and deprecate existing pools.
    bytes32 public constant POOL_LISTING_ROLE = keccak256("POOL_LISTING_ROLE");
    /// @notice Role allowed to set the loan evaluator.
    bytes32 public constant LOAN_UPDATER_ROLE = keccak256("LOAN_UPDATER_ROLE");
    /// @notice Role allowed to set the liquidation engine.
    bytes32 public constant LIQUIDATION_UPDATER_ROLE = keccak256("LIQUIDATION_UPDATER_ROLE");
    /// @notice Role allowed to enable or disable bad debt socialisation.
    bytes32 public constant BAD_DEBT_CONFIG_ROLE = keccak256("BAD_DEBT_CONFIG_ROLE");
    /// @notice Role allowed to set lending app metadata.
    bytes32 public constant METADATA_CONFIG_ROLE = keccak256("METADATA_CONFIG_ROLE");

    /// @dev Evaluator used to assess loan health and liquidatability.
    ILoanEvaluator private _loanEvaluator;
    /// @dev Engine used to compute the collateral to seize and borrows to repay during liquidation.
    ILiquidationEngine private _liquidationEngine;
    /// @dev Whether a liquidation that leaves the violator with debt but no collateral writes that debt off.
    bool private _socialiseBadDebt;

    /// @dev Listed pools keyed by address, each mapped to its `PoolStatus`. Deprecated pools remain in the map so the
    ///      listing stays enumerable.
    EnumerableMap.AddressToUintMap private _pools;

    /// @notice Emitted when the loan evaluator is updated.
    /// @param oldLoanEvaluator Previous loan evaluator address.
    /// @param newLoanEvaluator New loan evaluator address.
    event LoanEvaluatorSet(address indexed oldLoanEvaluator, address indexed newLoanEvaluator);
    /// @notice Emitted when the liquidation engine is updated.
    /// @param oldLiquidationEngine Previous liquidation engine address.
    /// @param newLiquidationEngine New liquidation engine address.
    event LiquidationEngineSet(address indexed oldLiquidationEngine, address indexed newLiquidationEngine);
    /// @notice Emitted when bad debt socialisation is enabled or disabled.
    /// @param enabled Whether bad debt socialisation is now enabled.
    event BadDebtSocialisationSet(bool enabled);
    /// @notice Emitted when the lending app metadata is set.
    /// @param jsonPayload New JSON metadata payload.
    event MetadataSet(string jsonPayload);
    /// @notice Emitted when a pool is added to the listing.
    /// @param pool Added pool address.
    event PoolAdded(address indexed pool);
    /// @notice Emitted when a pool's deprecation status changes.
    /// @param pool Affected pool address.
    /// @param deprecated New deprecation status; true if deprecated, false if reactivated.
    event PoolDeprecationSet(address indexed pool, bool deprecated);
    /// @notice Emitted when collateral is deposited into a pool.
    /// @param pool Pool the collateral was deposited into.
    /// @param onBehalfOf Account whose loan was credited with the collateral.
    /// @param caller Account that provided the underlying.
    /// @param assets Underlying amount deposited.
    /// @param shares Pool shares the deposit minted, or zero for a pool without shares.
    event CollateralDeposited(
        IPool indexed pool, address indexed onBehalfOf, address indexed caller, uint256 assets, uint256 shares
    );
    /// @notice Emitted when collateral is withdrawn from a pool.
    /// @param pool Pool the collateral was withdrawn from.
    /// @param onBehalfOf Account whose loan was debited.
    /// @param caller Account that executed the withdrawal, either `onBehalfOf` or an account it authorised.
    /// @param receiver Account that received the underlying.
    /// @param assets Underlying amount withdrawn.
    /// @param shares Pool shares the withdrawal burned, or zero for a pool without shares.
    event CollateralWithdrawn(
        IPool indexed pool, address indexed onBehalfOf, address caller, address receiver, uint256 assets, uint256 shares
    );
    /// @notice Emitted when underlying is borrowed from a pool.
    /// @param pool Pool borrowed from.
    /// @param onBehalfOf Account whose loan was assigned the debt.
    /// @param caller Account that executed the borrow, either `onBehalfOf` or an account it authorised.
    /// @param receiver Account that received the underlying.
    /// @param amount Underlying amount borrowed.
    event Borrowed(IPool indexed pool, address indexed onBehalfOf, address caller, address receiver, uint256 amount);
    /// @notice Emitted when debt is repaid in a pool outside a liquidation.
    /// @param pool Pool the debt was repaid in.
    /// @param onBehalfOf Account whose debt was reduced.
    /// @param caller Account that provided the underlying.
    /// @param amount Underlying amount repaid.
    event Repaid(IPool indexed pool, address indexed onBehalfOf, address indexed caller, uint256 amount);
    /// @notice Emitted when a violator's debt is repaid in a pool during a liquidation.
    /// @param pool Pool the debt was repaid in.
    /// @param violator Account whose debt was reduced.
    /// @param liquidator Account that provided the underlying.
    /// @param amount Underlying amount repaid.
    event LiquidationRepaid(IPool indexed pool, address indexed violator, address indexed liquidator, uint256 amount);
    /// @notice Emitted when collateral is seized from a violator during a liquidation.
    /// @param pool Pool the collateral was seized from.
    /// @param violator Account whose collateral was seized.
    /// @param liquidator Account that received the seized collateral.
    /// @param assets Underlying amount seized.
    /// @param shares Pool shares the seizure moved to `liquidator`, or zero for a pool without shares.
    event CollateralSeized(
        IPool indexed pool, address indexed violator, address indexed liquidator, uint256 assets, uint256 shares
    );
    /// @notice Emitted when a violator's remaining debt in a pool is written off during a liquidation that left its
    ///         loan with no collateral.
    /// @param pool Pool the debt was written off in.
    /// @param violator Account whose debt was written off.
    /// @param liquidator Account whose liquidation left the loan with no collateral.
    /// @param amount Underlying amount of debt written off.
    event BadDebtSocialised(IPool indexed pool, address indexed violator, address indexed liquidator, uint256 amount);
    /// @notice Emitted once a loan is liquidated, after its borrows are repaid, its collateral is seized and any bad
    ///         debt is written off.
    /// @param violator Account whose loan was liquidated.
    /// @param liquidator Account that repaid the borrows and received the seized collateral.
    /// @param health Health of the loan before the liquidation, as reported by the loan evaluator.
    event Liquidated(address indexed violator, address indexed liquidator, uint256 health);

    /// @notice Reverts when a loan evaluator does not support `ILoanEvaluator`.
    /// @param loanEvaluator Invalid loan evaluator address.
    error InvalidLoanEvaluator(address loanEvaluator);
    /// @notice Reverts when a liquidation engine does not support `ILiquidationEngine`.
    /// @param liquidationEngine Invalid liquidation engine address.
    error InvalidLiquidationEngine(address liquidationEngine);
    /// @notice Reverts when setting bad debt socialisation to the status it already has.
    /// @param enabled The unchanged bad debt socialisation status.
    error SocialiseBadDebtUnchanged(bool enabled);
    /// @notice Reverts when a pool does not support `IPool`.
    /// @param pool Invalid pool address.
    error InvalidPool(address pool);
    /// @notice Reverts when adding a pool that is already listed.
    /// @param pool Already-listed pool address.
    error PoolAlreadyAdded(address pool);
    /// @notice Reverts when operating on a pool that is not listed.
    /// @param pool Unlisted pool address.
    error PoolNotListed(address pool);
    /// @notice Reverts when setting a pool's deprecation status to the status it already has.
    /// @param pool Affected pool address.
    /// @param deprecated The unchanged deprecation status.
    error PoolDeprecatedUnchanged(address pool, bool deprecated);
    /// @notice Reverts when operating on a deprecated pool.
    /// @param pool Deprecated pool address.
    error PoolDeprecated(address pool);
    /// @notice Reverts when an action would leave the account's loan unhealthy.
    /// @param account The account whose loan would become unhealthy.
    error LoanUnhealthy(address account);
    /// @notice Reverts when attempting to liquidate a loan that is not liquidatable.
    /// @param account The account whose loan is not liquidatable.
    error LoanNotLiquidatable(address account);

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a LendingCore clone.
    /// @dev Callable once per clone.
    /// @param loanEvaluator_ Initial loan evaluator; must support `ILoanEvaluator`.
    /// @param liquidationEngine_ Initial liquidation engine; must support `ILiquidationEngine`.
    /// @param defaultAdmin Initial default admin role member.
    /// @param hookUpdater Initial hook updater role member.
    /// @param initialHookReceiver Initial hook receiver, or the zero address to disable hooks.
    /// @param initialBeforeHookBitmap Initial before-hook bitmap.
    /// @param initialAfterHookBitmap Initial after-hook bitmap.
    /// @param poolLister Initial pool listing role member.
    /// @param loanUpdater Initial loan updater role member.
    /// @param liquidationUpdater Initial liquidation updater role member.
    /// @param badDebtConfigurator Initial bad debt configurator role member.
    /// @param metadataConfigurator Initial metadata configurator role member.
    /// @param initialSocialiseBadDebt Whether bad debt socialisation starts enabled; see `setSocialiseBadDebt`.
    /// @param jsonPayload Initial JSON metadata payload.
    /// @param initialPools Initial pools to list as active.
    function initialize(
        address loanEvaluator_,
        address liquidationEngine_,
        address defaultAdmin,
        address hookUpdater,
        address initialHookReceiver,
        uint256 initialBeforeHookBitmap,
        uint256 initialAfterHookBitmap,
        address poolLister,
        address loanUpdater,
        address liquidationUpdater,
        address badDebtConfigurator,
        address metadataConfigurator,
        bool initialSocialiseBadDebt,
        string calldata jsonPayload,
        address[] calldata initialPools
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializeAuthorisable("LendingCore", "1");
        _initializeHookable(hookUpdater, initialHookReceiver, initialBeforeHookBitmap, initialAfterHookBitmap);

        _setLoanEvaluator(loanEvaluator_);
        _setLiquidationEngine(liquidationEngine_);
        _setSocialiseBadDebt(initialSocialiseBadDebt);
        _setMetadata(jsonPayload);

        /// @dev If both `defaultAdmin` and `poolLister` are the zero address, no further pools can be listed.
        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (poolLister != address(0)) _grantRole(POOL_LISTING_ROLE, poolLister);
        if (loanUpdater != address(0)) _grantRole(LOAN_UPDATER_ROLE, loanUpdater);
        if (liquidationUpdater != address(0)) _grantRole(LIQUIDATION_UPDATER_ROLE, liquidationUpdater);
        if (badDebtConfigurator != address(0)) _grantRole(BAD_DEBT_CONFIG_ROLE, badDebtConfigurator);
        if (metadataConfigurator != address(0)) _grantRole(METADATA_CONFIG_ROLE, metadataConfigurator);

        for (uint256 i; i < initialPools.length; ++i) {
            _addPool(initialPools[i]);
        }
    }

    /// @notice Sets the loan evaluator used to assess loan health.
    /// @dev Reverts if `newLoanEvaluator` does not support `ILoanEvaluator`.
    /// @param newLoanEvaluator New loan evaluator.
    function setLoanEvaluator(address newLoanEvaluator) external onlyRole(LOAN_UPDATER_ROLE) {
        _setLoanEvaluator(newLoanEvaluator);
    }

    /// @notice Sets the liquidation engine used to compute liquidations.
    /// @dev Reverts if `newLiquidationEngine` does not support `ILiquidationEngine`.
    /// @param newLiquidationEngine New liquidation engine.
    function setLiquidationEngine(address newLiquidationEngine) external onlyRole(LIQUIDATION_UPDATER_ROLE) {
        _setLiquidationEngine(newLiquidationEngine);
    }

    /// @notice Enables or disables bad debt socialisation.
    /// @dev Reverts if bad debt socialisation already has the requested status. Disabling it does not avoid the loss,
    ///      only defers it: the debt stays in the pool as an asset that will never be repaid, and keeps accruing
    ///      interest, so the share price overstates what the pool holds and the last depositors to redeem bear the
    ///      whole of it, unless someone covers the loss by repaying the debt through `repay`.
    /// @param enabled True to enable bad debt socialisation, false to disable it.
    function setSocialiseBadDebt(bool enabled) external onlyRole(BAD_DEBT_CONFIG_ROLE) {
        if (enabled == _socialiseBadDebt) revert SocialiseBadDebtUnchanged(enabled);

        _setSocialiseBadDebt(enabled);
    }

    /// @inheritdoc ILendingCore
    function setMetadata(string calldata jsonPayload) external onlyRole(METADATA_CONFIG_ROLE) {
        _setMetadata(jsonPayload);
    }

    /// @notice Adds `pool` to the pool listing, making it available for user operations.
    /// @dev Reverts if `pool` does not support `IPool` or is already listed. Listing is permanent and raises the gas of
    ///      every loan check; see `_addPool`.
    /// @param pool The pool to add.
    function addPool(address pool) external onlyRole(POOL_LISTING_ROLE) {
        _addPool(pool);
    }

    /// @notice Sets whether a listed `pool` is deprecated.
    /// @dev A deprecated pool remains listed and enumerable but is wound down. Reverts if `pool` is not listed or
    ///      already has the requested deprecation status.
    /// @param pool The pool to update.
    /// @param deprecated True to deprecate the pool, false to reactivate it.
    function setDeprecatePool(address pool, bool deprecated) external onlyRole(POOL_LISTING_ROLE) {
        (bool exists, uint256 status) = _pools.tryGet(pool);
        if (!exists) revert PoolNotListed(pool);
        if (deprecated == (status == uint256(PoolStatus.DEPRECATED))) revert PoolDeprecatedUnchanged(pool, deprecated);

        _pools.set(pool, uint256(deprecated ? PoolStatus.DEPRECATED : PoolStatus.ACTIVE));
        emit PoolDeprecationSet(pool, deprecated);
    }

    /// @inheritdoc ILendingCore
    /// @dev Requires no authorisation from `onBehalfOf`, since crediting collateral only improves its loan.
    function depositCollateral(IPool pool, uint256 assets, uint256 shares, address onBehalfOf)
        external
        nonReentrant
        returns (uint256 assetsDeposited, uint256 sharesMinted)
    {
        _fireHook(
            Phase.BEFORE,
            ActionLib.LC_DEPOSIT_COLLATERAL,
            abi.encode(onBehalfOf, msg.sender, msg.sender, pool, assets, shares)
        );

        _requirePoolActive(pool);
        (assetsDeposited, sharesMinted) = pool.depositCollateral(msg.sender, assets, shares, onBehalfOf);

        emit CollateralDeposited(pool, onBehalfOf, msg.sender, assetsDeposited, sharesMinted);

        _fireHook(
            Phase.AFTER,
            ActionLib.LC_DEPOSIT_COLLATERAL,
            abi.encode(onBehalfOf, msg.sender, msg.sender, pool, assetsDeposited, sharesMinted)
        );
    }

    /// @inheritdoc ILendingCore
    /// @dev Reverts unless the caller is `onBehalfOf` or authorised by it.
    function withdrawCollateral(IPool pool, uint256 assets, uint256 shares, address onBehalfOf, address receiver)
        external
        nonReentrant
        returns (uint256 assetsWithdrawn, uint256 sharesBurned)
    {
        _requireSenderAuthorised(onBehalfOf);

        _fireHook(
            Phase.BEFORE,
            ActionLib.LC_WITHDRAW_COLLATERAL,
            abi.encode(onBehalfOf, receiver, msg.sender, pool, assets, shares)
        );

        _requirePoolListed(pool);
        (assetsWithdrawn, sharesBurned) = pool.withdrawCollateral(onBehalfOf, assets, shares, receiver);

        _requireLoanHealthy(onBehalfOf);

        emit CollateralWithdrawn(pool, onBehalfOf, msg.sender, receiver, assetsWithdrawn, sharesBurned);

        _fireHook(
            Phase.AFTER,
            ActionLib.LC_WITHDRAW_COLLATERAL,
            abi.encode(onBehalfOf, receiver, msg.sender, pool, assetsWithdrawn, sharesBurned)
        );
    }

    /// @inheritdoc ILendingCore
    /// @dev Reverts unless the caller is `onBehalfOf` or authorised by it.
    function borrow(IPool pool, uint256 amount, address onBehalfOf, address receiver) external nonReentrant {
        _requireSenderAuthorised(onBehalfOf);

        _fireHook(Phase.BEFORE, ActionLib.LC_BORROW, abi.encode(onBehalfOf, receiver, msg.sender, pool, amount));

        _requirePoolActive(pool);
        pool.borrow(onBehalfOf, amount, receiver);

        _requireLoanHealthy(onBehalfOf);

        emit Borrowed(pool, onBehalfOf, msg.sender, receiver, amount);

        _fireHook(Phase.AFTER, ActionLib.LC_BORROW, abi.encode(onBehalfOf, receiver, msg.sender, pool, amount));
    }

    /// @inheritdoc ILendingCore
    /// @dev Requires no authorisation from `onBehalfOf`, since repaying its debt only improves its loan.
    function repay(IPool pool, uint256 amount, address onBehalfOf) external nonReentrant returns (uint256 repayment) {
        _fireHook(Phase.BEFORE, ActionLib.LC_REPAY, abi.encode(onBehalfOf, msg.sender, msg.sender, pool, amount));

        _requirePoolListed(pool);
        repayment = pool.repay(msg.sender, amount, onBehalfOf);

        emit Repaid(pool, onBehalfOf, msg.sender, repayment);

        _fireHook(Phase.AFTER, ActionLib.LC_REPAY, abi.encode(onBehalfOf, msg.sender, msg.sender, pool, repayment));
    }

    /// @inheritdoc ILendingCore
    /// @dev When bad debt socialisation is enabled and the liquidation leaves the violator with debt but no collateral
    ///      in any listed pool, the remaining debt is written off in every pool that carries it.
    ///
    ///      The loan has no collateral left when every collateral amount in underlying is zero, which is not the same
    ///      as the violator holding no collateral tokens. Once a pool's share price is below one, a share balance can
    ///      price to zero underlying, and such shares cannot be seized. A seizure names an amount of underlying and
    ///      must be non-zero, so even the smallest, of one unit, needs more shares than the violator holds. Checking
    ///      share balances would leave such a loan unable ever to socialise its debt. The violator instead keeps the
    ///      shares and can withdraw them once the debt is written off. They are worth less than one unit of underlying
    ///      at the write-off, and only dust however far the share price later recovers.
    function liquidate(address violator, LoanPosition[] calldata reqCols, LoanPosition[] calldata reqBors)
        external
        nonReentrant
    {
        _fireHook(Phase.BEFORE, ActionLib.LC_LIQUIDATE, abi.encode(violator, msg.sender, msg.sender, reqCols, reqBors));

        Loan memory loan = loanOf(violator);
        (bool liquidatable, uint256 health) = _loanEvaluator.isLoanLiquidatable(loan);
        if (!liquidatable) revert LoanNotLiquidatable(violator);

        /// @dev No explicit pool-listing check is needed on the positions below: `loan` is built only from the
        ///      violator's positions on listed pools, and the engine only acts on positions present in `loan`. A
        ///      requested position the loan does not hold is either rejected or returned with a zero amount, and zero
        ///      amounts are skipped below, so such a position never reaches a pool even where that pool is not listed.
        (LoanPosition[] memory cols, LoanPosition[] memory bors) =
            _liquidationEngine.liquidate(loan, health, reqCols, reqBors, _loanEvaluator);

        /// @dev Repay the violator's borrows on behalf of the liquidator, replacing each amount with the repayment the
        ///      pool applied. Zero amounts are skipped, since repaying nothing would still fire the pool's hooks.
        for (uint256 i = 0; i < bors.length; i++) {
            LoanPosition memory bor = bors[i];
            if (bor.amount == 0) continue;
            bor.amount = bor.pool.repay(msg.sender, bor.amount, violator);
            emit LiquidationRepaid(bor.pool, violator, msg.sender, bor.amount);
        }

        /// @dev Seize the violator's collateral rather than withdraw so that a pool settles it out of the position
        ///      itself rather than out of the liquidity it has available, replacing each amount with the underlying the
        ///      pool seized. Zero amounts are skipped, since seizing nothing would still fire the pool's hooks.
        for (uint256 i = 0; i < cols.length; i++) {
            LoanPosition memory col = cols[i];
            if (col.amount == 0) continue;
            uint256 sharesSeized;
            (col.amount, sharesSeized) = col.pool.seizeCollateral(violator, col.amount, msg.sender);
            emit CollateralSeized(col.pool, violator, msg.sender, col.amount, sharesSeized);
        }

        /// @dev Write off the violator's remaining debt in every pool that carries it once the loan holds no collateral
        ///      in any listed pool. The loan is read again after the seizures, so the check rests on what the pools
        ///      hold rather than on each pool settling a seizure to exactly the amount the engine named. `loanOf` lists
        ///      only non-zero positions, so an empty collateral list means every collateral amount in underlying is
        ///      zero.
        LoanPosition[] memory borsWrittenOff;
        if (_socialiseBadDebt) {
            ILendingCore.Loan memory loanAfter = loanOf(violator);
            if (loanAfter.collaterals.length == 0) {
                borsWrittenOff = loanAfter.borrows;
                for (uint256 i = 0; i < borsWrittenOff.length; i++) {
                    LoanPosition memory borWrittenOff = borsWrittenOff[i];
                    borWrittenOff.amount = borWrittenOff.pool.writeOffDebt(violator);
                    emit BadDebtSocialised(borWrittenOff.pool, violator, msg.sender, borWrittenOff.amount);
                }
            }
        }

        emit Liquidated(violator, msg.sender, health);

        _fireHook(
            Phase.AFTER,
            ActionLib.LC_LIQUIDATE,
            abi.encode(violator, msg.sender, msg.sender, cols, bors, borsWrittenOff)
        );
    }

    /// @notice The lifecycle status of `pool`.
    /// @dev Returns `PoolStatus.NONE` for pools that are not listed; does not revert.
    /// @param pool The pool to query.
    /// @return The pool's `PoolStatus`: `NONE` if not listed, otherwise `ACTIVE` or `DEPRECATED`.
    function poolStatus(address pool) external view returns (PoolStatus) {
        (bool exists, uint256 status) = _pools.tryGet(pool);
        return exists ? PoolStatus(status) : PoolStatus.NONE;
    }

    /// @notice Whether `pool` is listed (active or deprecated).
    /// @param pool The pool to query.
    /// @return True if the pool is listed, false otherwise.
    function isPoolAdded(address pool) external view returns (bool) {
        return _pools.contains(pool);
    }

    /// @notice All listed pools, each paired with its status.
    /// @return infos The listed pools and their statuses.
    function pools() external view returns (PoolInfo[] memory infos) {
        uint256 count = _pools.length();
        infos = new PoolInfo[](count);
        for (uint256 i; i < count; ++i) {
            (address pool, uint256 status) = _pools.at(i);
            infos[i] = PoolInfo({pool: pool, status: PoolStatus(status)});
        }
    }

    /// @inheritdoc ILendingCore
    function loanEvaluator() external view returns (address) {
        return address(_loanEvaluator);
    }

    /// @inheritdoc ILendingCore
    function liquidationEngine() external view returns (address) {
        return address(_liquidationEngine);
    }

    /// @notice Whether bad debt socialisation is enabled.
    /// @return True if a liquidation that leaves the violator with debt but no collateral writes that debt off.
    function socialiseBadDebt() external view returns (bool) {
        return _socialiseBadDebt;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "LendingCore";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable, Authorisable)
        returns (bool)
    {
        return interfaceId == type(ILendingCore).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    /// @inheritdoc ILendingCore
    function loanOf(address account) public view returns (Loan memory loan) {
        loan.account = account;

        uint256 poolCount = _pools.length();
        LoanPosition[] memory collaterals = new LoanPosition[](poolCount);
        LoanPosition[] memory borrows = new LoanPosition[](poolCount);
        uint256 collateralCount;
        uint256 borrowCount;

        for (uint256 i; i < poolCount; ++i) {
            (address poolAddress,) = _pools.at(i);
            IPool pool = IPool(poolAddress);

            uint256 collateral = pool.collateralOf(account);
            if (collateral != 0) collaterals[collateralCount++] = LoanPosition({pool: pool, amount: collateral});

            uint256 debt = pool.debtOf(account);
            if (debt != 0) borrows[borrowCount++] = LoanPosition({pool: pool, amount: debt});
        }

        loan.collaterals = collaterals.truncate(collateralCount);
        loan.borrows = borrows.truncate(borrowCount);
    }

    /// @notice Sets the loan evaluator, validating it supports the expected interface.
    /// @param  newLoanEvaluator  Loan evaluator used to assess loan health
    function _setLoanEvaluator(address newLoanEvaluator) internal {
        if (!ERC165Checker.supportsInterface(newLoanEvaluator, type(ILoanEvaluator).interfaceId)) {
            revert InvalidLoanEvaluator(newLoanEvaluator);
        }

        address oldLoanEvaluator = address(_loanEvaluator);
        _loanEvaluator = ILoanEvaluator(newLoanEvaluator);
        emit LoanEvaluatorSet(oldLoanEvaluator, newLoanEvaluator);
    }

    /// @notice Sets the liquidation engine, validating it supports the expected interface.
    /// @param  newLiquidationEngine  Liquidation engine used to compute liquidations
    function _setLiquidationEngine(address newLiquidationEngine) internal {
        if (!ERC165Checker.supportsInterface(newLiquidationEngine, type(ILiquidationEngine).interfaceId)) {
            revert InvalidLiquidationEngine(newLiquidationEngine);
        }

        address oldLiquidationEngine = address(_liquidationEngine);
        _liquidationEngine = ILiquidationEngine(newLiquidationEngine);
        emit LiquidationEngineSet(oldLiquidationEngine, newLiquidationEngine);
    }

    /// @notice Sets whether bad debt socialisation is enabled.
    /// @param  enabled Whether bad debt socialisation is enabled.
    function _setSocialiseBadDebt(bool enabled) internal {
        _socialiseBadDebt = enabled;
        emit BadDebtSocialisationSet(enabled);
    }

    /// @notice Emits new lending app metadata.
    /// @param jsonPayload New JSON metadata payload.
    function _setMetadata(string calldata jsonPayload) internal {
        emit MetadataSet(jsonPayload);
    }

    /// @dev Does not check that the `pool` is bound to `this` contract. Every listed pool, deprecated or not, adds two
    ///      external calls to each loan built by `loanOf`, and so to every withdrawal, borrow and liquidation. Pools
    ///      cannot be delisted so the cost only grows. It's the lister's responsibility to ensure a reasonable length.
    function _addPool(address pool) internal {
        if (!ERC165Checker.supportsInterface(pool, type(IPool).interfaceId)) revert InvalidPool(pool);
        if (_pools.contains(pool)) revert PoolAlreadyAdded(pool);

        _pools.set(pool, uint256(PoolStatus.ACTIVE));
        emit PoolAdded(pool);
    }

    /// @dev Reverts unless `pool` is listed. Deprecated pools are allowed so positions can be wound down.
    function _requirePoolListed(IPool pool) internal view {
        if (!_pools.contains(address(pool))) revert PoolNotListed(address(pool));
    }

    /// @dev Reverts unless `pool` is listed and active (not deprecated).
    function _requirePoolActive(IPool pool) internal view {
        (bool exists, uint256 status) = _pools.tryGet(address(pool));
        if (!exists) revert PoolNotListed(address(pool));
        if (status == uint256(PoolStatus.DEPRECATED)) revert PoolDeprecated(address(pool));
    }

    /// @dev Reverts unless the loan evaluator finds `account`'s loan healthy.
    function _requireLoanHealthy(address account) internal view {
        if (!_loanEvaluator.isLoanHealthy(loanOf(account))) revert LoanUnhealthy(account);
    }
}
```

### src/liquidation/DisabledLiquidationEngine.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {ILendingCore} from "../lending-core/interfaces/ILendingCore.sol";
import {ILoanEvaluator} from "../loan/interfaces/ILoanEvaluator.sol";
import {ILiquidationEngine} from "./interfaces/ILiquidationEngine.sol";

/// @title DisabledLiquidationEngine
/// @notice Liquidation engine that disables liquidations entirely; every call to {liquidate} reverts.
/// @dev Set as the active engine on the lending core when liquidations must be turned off.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract DisabledLiquidationEngine is ILiquidationEngine, Initializable {
    /// @notice Thrown whenever a liquidation is attempted while liquidations are disabled.
    error LiquidationsDisabled();

    /// @notice Disables initialization on the implementation contract.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a stateless clone.
    /// @dev Callable once per clone.
    function initialize() external initializer {}

    /// @inheritdoc ILiquidationEngine
    function liquidate(
        ILendingCore.Loan calldata,
        uint256,
        ILendingCore.LoanPosition[] calldata,
        ILendingCore.LoanPosition[] calldata,
        ILoanEvaluator
    ) external pure returns (ILendingCore.LoanPosition[] memory, ILendingCore.LoanPosition[] memory) {
        revert LiquidationsDisabled();
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "DisabledLiquidationEngine";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ILiquidationEngine).interfaceId || interfaceId == type(IVersioned).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }
}
```

### src/liquidation/FullLiquidationEngine.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {ILendingCore} from "../lending-core/interfaces/ILendingCore.sol";
import {LoanPositionLib} from "../lib/LoanPositionLib.sol";
import {ILoanEvaluator} from "../loan/interfaces/ILoanEvaluator.sol";
import {IPool} from "../pool/interfaces/IPool.sol";
import {ILiquidationEngine} from "./interfaces/ILiquidationEngine.sol";

/// @title FullLiquidationEngine
/// @notice Liquidation engine that always closes the whole loan: every borrow is repaid in full and every collateral is
///         seized in full. There are no partial liquidations and no capped liquidation bonus, so the liquidator
///         receives whatever collateral remains in excess of the debt they repay.
/// @dev The engine performs no arithmetic; it validates the liquidator's requested amounts against the loan and then
///      returns the loan's positions unchanged. `reqCols` amounts are treated as minimums and `reqBors` amounts as
///      maximums, bounding what the liquidator receives and pays without requiring them to predict the loan exactly.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract FullLiquidationEngine is ILiquidationEngine, Initializable {
    using LoanPositionLib for ILendingCore.LoanPosition[];

    /// @notice Thrown when `reqCols` names the same pool more than once.
    error DuplicateRequestedCollateral();
    /// @notice Thrown when `reqBors` names the same pool more than once.
    error DuplicateRequestedBorrow();
    /// @notice Thrown when the loan holds less collateral than the liquidator requires to seize.
    /// @param pool The pool whose collateral falls short.
    /// @param minAmount The minimum amount the liquidator requested to seize.
    /// @param loanAmount The amount the loan actually holds, all of which would be seized.
    error InsufficientCollateral(IPool pool, uint256 minAmount, uint256 loanAmount);
    /// @notice Thrown when the loan holds a borrow the liquidator did not request to repay.
    /// @param pool The pool whose borrow was left out of `reqBors`.
    error BorrowNotRequested(IPool pool);
    /// @notice Thrown when the loan owes more than the liquidator is willing to repay.
    /// @param pool The pool whose debt exceeds the request.
    /// @param maxAmount The maximum amount the liquidator requested to repay.
    /// @param loanAmount The amount the loan actually owes, all of which would be repaid.
    error ExcessiveRepayment(IPool pool, uint256 maxAmount, uint256 loanAmount);

    /// @notice Disables initialization on the implementation contract.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a stateless clone.
    /// @dev Callable once per clone.
    function initialize() external initializer {}

    /// @inheritdoc ILiquidationEngine
    /// @dev Seizes every collateral and repays every borrow the loan holds, so the returned positions are always the
    ///      loan's own. The loan evaluator is unused: the resulting loan is empty and therefore healthy under any
    ///      evaluator.
    ///
    ///      The two validations are deliberately one-sided rather than requiring `reqCols`/`reqBors` to mirror the loan
    ///      exactly, since the loan may change between the request being made and the liquidation landing. A loan that
    ///      gains a collateral or loses a borrow in the meantime only hands the liquidator more or asks less of them,
    ///      so neither change trips the rules below, whereas requiring an exact match would let anyone invalidate a
    ///      pending liquidation for dust. Losing collateral or gaining debt trips them wherever the liquidator would
    ///      then receive less than they asked for or repay more than they agreed to, including a borrow they did not
    ///      name.
    ///
    ///      A violator can still inflate the caller's gas by dusting collateral into pools the loan does not yet hold,
    ///      lengthening the seizure. That is bounded by the number of positions a loan can hold and every dusted wei is
    ///      handed to the liquidator, so it is accepted rather than defended against.
    function liquidate(
        ILendingCore.Loan calldata loan,
        uint256,
        ILendingCore.LoanPosition[] calldata reqCols,
        ILendingCore.LoanPosition[] calldata reqBors,
        ILoanEvaluator
    ) external pure returns (ILendingCore.LoanPosition[] memory, ILendingCore.LoanPosition[] memory) {
        _validateRequestedCollaterals(loan.collaterals, reqCols);
        _validateRequestedBorrows(loan.borrows, reqBors);

        return (loan.collaterals, loan.borrows);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "FullLiquidationEngine";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ILiquidationEngine).interfaceId || interfaceId == type(IVersioned).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }

    /// @dev Checks each requested collateral against the loan, whose balance must cover the requested minimum. A
    ///      collateral the loan does not hold is treated as a position of zero, so only a minimum of zero may name it.
    ///      Collaterals the loan holds but the request omits are seized regardless: extra collateral only ever benefits
    ///      the liquidator, and leaving them out of the check is what stops a dust deposit from blocking the
    ///      liquidation.
    /// @param cols The loan's collateral positions.
    /// @param reqCols The requested collateral positions, whose amounts are minimums. Every amount is taken as is so a
    ///        request of `type(uint256).max` is just a minimum the loan cannot meet and reverts. The whole position is
    ///        seized either way, so a liquidator wanting all of it can simply request zero.
    function _validateRequestedCollaterals(
        ILendingCore.LoanPosition[] calldata cols,
        ILendingCore.LoanPosition[] calldata reqCols
    ) private pure {
        if (reqCols.hasDuplicatePool()) {
            revert DuplicateRequestedCollateral();
        }

        for (uint256 i; i < reqCols.length; ++i) {
            IPool pool = reqCols[i].pool;

            (bool found, uint256 index) = cols.findPosition(pool);
            uint256 colAmount = found ? cols[index].amount : 0;
            if (reqCols[i].amount > colAmount) revert InsufficientCollateral(pool, reqCols[i].amount, colAmount);
        }
    }

    /// @dev Checks each of the loan's borrows against the request. Every borrow the loan holds must be named, and the
    ///      request's maximum must cover what is owed. Requests naming a borrow the loan does not hold are ignored
    ///      rather than rejected: the position may have been repaid since the request was made, and ignoring it is what
    ///      stops a third-party repayment from blocking the liquidation.
    /// @param bors The loan's borrow positions.
    /// @param reqBors The requested borrow positions, whose amounts are maximums.
    function _validateRequestedBorrows(
        ILendingCore.LoanPosition[] calldata bors,
        ILendingCore.LoanPosition[] calldata reqBors
    ) private pure {
        if (reqBors.hasDuplicatePool()) revert DuplicateRequestedBorrow();

        for (uint256 i; i < bors.length; ++i) {
            IPool pool = bors[i].pool;

            (bool found, uint256 index) = reqBors.findPosition(pool);
            if (!found) revert BorrowNotRequested(pool);
            if (reqBors[index].amount < bors[i].amount) {
                revert ExcessiveRepayment(pool, reqBors[index].amount, bors[i].amount);
            }
        }
    }
}
```

### src/liquidation/TargetHealthLiquidationEngine.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {ILendingCore} from "../lending-core/interfaces/ILendingCore.sol";
import {LoanPositionLib} from "../lib/LoanPositionLib.sol";
import {MathUtils} from "../lib/MathUtils.sol";
import {ILoanEvaluator} from "../loan/interfaces/ILoanEvaluator.sol";
import {OracleConsumer} from "../oracle-consumer/abstract/OracleConsumer.sol";
import {IPool} from "../pool/interfaces/IPool.sol";
import {ILiquidationEngine} from "./interfaces/ILiquidationEngine.sol";

/// @title TargetHealthLiquidationEngine
/// @notice Liquidation engine for partial liquidations, where the liquidator chooses which borrows to repay and which
///         collaterals to seize, earns a bonus on the collateral that grows as the loan's health falls, and is limited
///         in size by the health the loan must be left at.
/// @dev The engine validates the liquidator's request rather than sizing the liquidation itself: the liquidator names
///      exact collateral amounts and maximum repayments, and the engine either accepts them unchanged or reverts. It
///      never reallocates between positions, so no allocation policy is encoded here and the search for the most
///      profitable liquidation stays off-chain.
///
///      A request is accepted when all of the following hold:
///
///      1. Entitlement. Every unit of value repaid entitles the liquidator to `1 + bonus` units of collateral value,
///         where the bonus belongs to the collateral being seized. Because each collateral carries its own bonus, the
///         check is expressed as the repayment value each seizure consumes:
///         `sum(seizeValue / (1 + bonus)) <= sum(repayValue)`. Claiming less than the entitlement is allowed and the
///         remainder is forfeited, which only ever benefits the violator.
///      2. Close-out. A liquidation that repays every borrow is not bounded by the target, since a loan with no
///         debt is at maximum health, so it is allowed only on a loan that owes at most `closeOutThreshold`. A
///         larger loan must first be brought down by partial liquidations, and since the threshold is above
///         `minLeftoverValue`, they can always leave it owing an amount a close-out then accepts. A close-out may
///         still repay more than a partial liquidation to the target would have, but never more than the threshold.
///      3. Target health. Unless the liquidation repays every borrow, the loan's health after it must not exceed
///         `targetHealthFactor`, which is what bounds the size of a liquidation.
///      4. Dust. The liquidation must leave the loan with no borrows, or no collateral, or at least `minLeftoverValue`
///         of each, so that no loan is left too small to be worth liquidating again.
///
///      The engine values positions with its own oracle and reads health from the loan evaluator, so it depends on
///      three configurations it does not own. Nothing enforces any of them; it is the configuring admin's
///      responsibility to keep them consistent with the evaluator.
///
///      - Pricing. Its oracle should be the same one the loan evaluator uses. An engine priced differently to the
///        evaluator would pay bonuses computed on prices that disagree with the health the liquidation is measured
///        against.
///      - Health semantics. `targetHealthFactor` and the ramp bounds are compared directly against
///        `ILoanEvaluator.getLoanHealth`, which the interface defines only as "higher is better". This engine requires
///        an evaluator whose health is 18dp and whose solvency boundary is `1e18`.
///      - Bonuses. A liquidation takes collateral worth `1 + bonus` times the debt it clears, so it raises the loan's
///        health only while the loan's collateral is worth more than `1 + bonus` times its debt. Below that, every
///        liquidation lowers health, the target health check cannot bound its size, and the loan cannot be closed out
///        without leaving bad debt. That is expected of a loan that has fallen deep into liquidation, but each bonus
///        must be small enough that a loan at the solvency boundary is still above it. For an evaluator that discounts
///        each collateral's value by a factor `f` and values debt at par, that means `f * (1 + maxBonus) < 1` for every
///        collateral, or the equivalent under the evaluator's own weighting. Otherwise a loan that has only just become
///        liquidatable cannot be closed out without leaving bad debt. Anyone can extract it by borrowing to their limit
///        and liquidating themselves once the loan tips over, which may take no more than accrued interest, repeatably
///        and at any size.
///
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract TargetHealthLiquidationEngine is ILiquidationEngine, OracleConsumer {
    using LoanPositionLib for ILendingCore.LoanPosition[];
    using Math for uint256;

    /// @notice The bonus a collateral pays a liquidator, as a fraction of the value repaid, with 4 decimals.
    /// @dev The bonus ramps linearly from `minBonus` to `maxBonus` as health falls across the ramp bounds, so a riskier
    ///      collateral is configured with a larger `maxBonus`.
    /// @param minBonus Bonus paid at or above `bonusRampStartHealth`.
    /// @param maxBonus Bonus paid at or below `bonusRampEndHealth`; at least `minBonus`.
    /// @param isAdded Whether the collateral has been configured.
    struct CollateralBonus {
        uint16 minBonus;
        uint16 maxBonus;
        bool isAdded;
    }

    /// @notice Initial bonus configuration for a collateral.
    /// @param pool Pool to configure.
    /// @param minBonus Bonus paid at or above `bonusRampStartHealth`, with 4 decimals.
    /// @param maxBonus Bonus paid at or below `bonusRampEndHealth`, with 4 decimals.
    struct CollateralBonusConfig {
        IPool pool;
        uint16 minBonus;
        uint16 maxBonus;
    }

    /// @notice Role allowed to change the liquidation parameters.
    bytes32 public constant LIQUIDATION_CONFIG_ROLE = keccak256("LIQUIDATION_CONFIG_ROLE");

    uint256 private _targetHealthFactor; // 18dp, >= 1e18
    uint256 private _bonusRampStartHealth; // 18dp, > _bonusRampEndHealth, <= 1e18
    uint256 private _bonusRampEndHealth; // 18dp
    uint256 private _minLeftoverValue; // oracle numeraire, < _closeOutThreshold
    uint256 private _closeOutThreshold; // oracle numeraire, > _minLeftoverValue
    mapping(IPool pool => CollateralBonus) private _bonuses;

    /// @notice Emitted when the target health factor is updated.
    event TargetHealthFactorUpdated(uint256 oldTargetHealthFactor, uint256 newTargetHealthFactor);
    /// @notice Emitted when the bonus ramp bounds are updated.
    event BonusRampUpdated(uint256 oldStartHealth, uint256 oldEndHealth, uint256 newStartHealth, uint256 newEndHealth);
    /// @notice Emitted when the minimum leftover value is updated.
    event MinLeftoverValueUpdated(uint256 oldMinLeftoverValue, uint256 newMinLeftoverValue);
    /// @notice Emitted when the close-out threshold is updated.
    event CloseOutThresholdUpdated(uint256 oldCloseOutThreshold, uint256 newCloseOutThreshold);
    /// @notice Emitted when a collateral is configured for the first time.
    event PoolAdded(IPool indexed pool, uint16 minBonus, uint16 maxBonus);
    /// @notice Emitted when a configured collateral's bonuses are updated.
    event PoolBonusesUpdated(
        IPool indexed pool, uint16 oldMinBonus, uint16 oldMaxBonus, uint16 newMinBonus, uint16 newMaxBonus
    );

    /// @notice Thrown when configuring a pool that is already configured.
    error PoolAlreadyAdded(IPool pool);
    /// @notice Thrown when a pool has no bonus configuration.
    error PoolUnknown(IPool pool);
    /// @notice Thrown when the target health factor would leave a liquidated loan below the solvency boundary.
    error TargetHealthFactorTooLow(uint256 targetHealthFactor);
    /// @notice Thrown when a collateral's minimum bonus exceeds its maximum bonus.
    error BonusRangeInvalid(uint16 minBonus, uint16 maxBonus);
    /// @notice Thrown when the ramp does not fall, i.e. its start health is not above its end health.
    error BonusRampInvalid(uint256 startHealth, uint256 endHealth);
    /// @notice Thrown when the ramp starts above the solvency boundary, where no loan is liquidatable, so that no
    ///         liquidation could ever be paid the minimum bonus.
    error BonusRampStartTooHigh(uint256 startHealth);
    /// @notice Thrown when the close-out threshold would not be above the minimum leftover value, which would leave no
    ///         loan size that partial liquidations can reach and that a close-out then accepts.
    error CloseOutWindowEmpty(uint256 minLeftoverValue, uint256 closeOutThreshold);

    /// @notice Thrown when `reqCols` names the same pool more than once.
    error DuplicateRequestedCollateral();
    /// @notice Thrown when `reqBors` names the same pool more than once.
    error DuplicateRequestedBorrow();
    /// @notice Thrown when the loan holds less collateral than the liquidator requested to seize.
    /// @param pool The pool whose collateral falls short.
    /// @param reqAmount The amount the liquidator requested to seize.
    /// @param loanAmount The amount the loan actually holds.
    error InsufficientCollateral(IPool pool, uint256 reqAmount, uint256 loanAmount);
    /// @notice Thrown when a request repays nothing, since a liquidation that repays no debt is entitled to no
    ///         collateral and can only leave the loan as it found it.
    error NoRepayment();
    /// @notice Thrown when the repayment does not cover the collateral requested at the ruling bonuses.
    /// @param repayValue The value of the requested repayments.
    /// @param requiredValue The repayment value the requested seizures consume.
    error InsufficientRepayment(uint256 repayValue, uint256 requiredValue);
    /// @notice Thrown when the liquidation would repay every borrow of a loan that owes more than the close-out
    ///         threshold, which must instead be brought down by partial liquidations first.
    /// @param borrowValue The value of the borrows the loan owes.
    /// @param closeOutThreshold The maximum value of borrows a liquidation may repay in full.
    error CloseOutTooLarge(uint256 borrowValue, uint256 closeOutThreshold);
    /// @notice Thrown when the liquidation would leave the loan healthier than the target, i.e. it repays too much.
    /// @param healthAfter The health the loan would be left at.
    /// @param targetHealthFactor The maximum health a liquidation may leave the loan at.
    error TargetHealthExceeded(uint256 healthAfter, uint256 targetHealthFactor);
    /// @notice Thrown when the liquidation would leave the loan with too little of both sides to be worth liquidating
    ///         again, rather than closing out one side of it.
    /// @param remainingCollateralValue The value of the collateral the loan would be left holding.
    /// @param remainingBorrowValue The value of the borrows the loan would be left owing.
    error MustNotLeaveDust(uint256 remainingCollateralValue, uint256 remainingBorrowValue);

    /// @notice Locks the implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with role members, oracle configuration, and initial liquidation parameters.
    /// @dev Callable once per clone. Reverts atomically if any parameter or collateral configuration is invalid.
    /// @param defaultAdmin Initial default admin role member.
    /// @param oracleUpdater Initial oracle updater role member.
    /// @param liquidationConfigurator Initial liquidation configurator role member.
    /// @param oracle_ Initial oracle.
    /// @param targetHealthFactor_ Initial target health factor with 18 decimals.
    /// @param bonusRampStartHealth_ Initial health at or above which collaterals pay their minimum bonus.
    /// @param bonusRampEndHealth_ Initial health at or below which collaterals pay their maximum bonus.
    /// @param minLeftoverValue_ Initial minimum leftover value in the oracle numeraire.
    /// @param closeOutThreshold_ Initial close-out threshold in the oracle numeraire.
    /// @param collateralBonusConfigs Initial collateral bonus configurations.
    function initialize(
        address defaultAdmin,
        address oracleUpdater,
        address liquidationConfigurator,
        address oracle_,
        uint256 targetHealthFactor_,
        uint256 bonusRampStartHealth_,
        uint256 bonusRampEndHealth_,
        uint256 minLeftoverValue_,
        uint256 closeOutThreshold_,
        CollateralBonusConfig[] calldata collateralBonusConfigs
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializeOracleConsumer(oracleUpdater, oracle_);

        _updateTargetHealthFactor(targetHealthFactor_);
        _updateBonusRamp(bonusRampStartHealth_, bonusRampEndHealth_);
        // The threshold goes first: each is validated against the other's stored value, and both start at zero.
        _updateCloseOutThreshold(closeOutThreshold_);
        _updateMinLeftoverValue(minLeftoverValue_);

        for (uint256 i; i < collateralBonusConfigs.length; ++i) {
            CollateralBonusConfig calldata config = collateralBonusConfigs[i];
            _addPool(config.pool, config.minBonus, config.maxBonus);
        }

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (liquidationConfigurator != address(0)) _grantRole(LIQUIDATION_CONFIG_ROLE, liquidationConfigurator);
    }

    /// @notice Updates the maximum health a liquidation may leave the loan at.
    /// @dev Raising it allows larger liquidations, since a liquidation is bounded by the health it leaves behind.
    /// @param newTargetHealthFactor New target health factor with 18 decimals; at least `1e18`.
    function updateTargetHealthFactor(uint256 newTargetHealthFactor) external onlyRole(LIQUIDATION_CONFIG_ROLE) {
        _updateTargetHealthFactor(newTargetHealthFactor);
    }

    /// @notice Updates the health bounds the bonus ramps across.
    /// @dev Both bounds move together because the ramp is only meaningful as a falling interval.
    /// @param newStartHealth New health at or above which collaterals pay their minimum bonus, with 18 decimals; at
    ///        most `1e18`. Since no loan is liquidatable above `1e18`: a ramp starting higher would pay every
    ///        liquidation more than the minimum bonus.
    /// @param newEndHealth New health at or below which collaterals pay their maximum bonus, with 18 decimals.
    function updateBonusRamp(uint256 newStartHealth, uint256 newEndHealth) external onlyRole(LIQUIDATION_CONFIG_ROLE) {
        _updateBonusRamp(newStartHealth, newEndHealth);
    }

    /// @notice Updates the value of collateral and of borrows a partial liquidation must leave the loan with.
    /// @dev Setting it to zero disables the dust rule, since a loan can never be left with a negative value. It must
    ///      stay below the close-out threshold, so raising it may first require raising the threshold.
    /// @param newMinLeftoverValue New minimum leftover value in the oracle numeraire; below the close-out threshold.
    function updateMinLeftoverValue(uint256 newMinLeftoverValue) external onlyRole(LIQUIDATION_CONFIG_ROLE) {
        _updateMinLeftoverValue(newMinLeftoverValue);
    }

    /// @notice Updates the maximum value of borrows a liquidation may repay in full.
    /// @dev Raising it allows larger loans to be closed out in one liquidation, each of which may repay more than a
    ///      partial liquidation to the target would have. It should sit comfortably above the minimum leftover value,
    ///      e.g. twice it, so that a loan left at the dust floor can still be closed out after prices move or when a
    ///      borrow's base unit is worth a lot.
    /// @param newCloseOutThreshold New close-out threshold in the oracle numeraire; above the minimum leftover value.
    function updateCloseOutThreshold(uint256 newCloseOutThreshold) external onlyRole(LIQUIDATION_CONFIG_ROLE) {
        _updateCloseOutThreshold(newCloseOutThreshold);
    }

    /// @notice Configures a pool as collateral this engine can seize.
    /// @dev Collateral the engine has no configuration for cannot be seized, so this set should track the collateral
    ///      the paired loan evaluator recognises.
    /// @param pool Pool to configure.
    /// @param minBonus Bonus paid at or above the ramp's start health, with 4 decimals.
    /// @param maxBonus Bonus paid at or below the ramp's end health, with 4 decimals.
    function addPool(IPool pool, uint16 minBonus, uint16 maxBonus) external onlyRole(LIQUIDATION_CONFIG_ROLE) {
        _addPool(pool, minBonus, maxBonus);
    }

    /// @notice Updates a configured collateral's bonuses.
    /// @dev Both bonuses move together because they are only meaningful as the two ends of one ramp.
    /// @param pool Pool to update.
    /// @param newMinBonus New bonus paid at or above the ramp's start health, with 4 decimals.
    /// @param newMaxBonus New bonus paid at or below the ramp's end health, with 4 decimals.
    function updatePoolBonuses(IPool pool, uint16 newMinBonus, uint16 newMaxBonus)
        external
        onlyRole(LIQUIDATION_CONFIG_ROLE)
    {
        _checkBonusRange(newMinBonus, newMaxBonus);

        CollateralBonus storage collateralBonus = _getCollateralBonusStorage(pool);
        uint16 oldMinBonus = collateralBonus.minBonus;
        uint16 oldMaxBonus = collateralBonus.maxBonus;
        collateralBonus.minBonus = newMinBonus;
        collateralBonus.maxBonus = newMaxBonus;

        emit PoolBonusesUpdated(pool, oldMinBonus, oldMaxBonus, newMinBonus, newMaxBonus);
    }

    /// @inheritdoc ILiquidationEngine
    /// @dev Seizes and repays exactly what the resolved request names, so both returned arrays are bounded by the
    ///      request. `reqCols` amounts are exact, with `type(uint256).max` naming the whole position, and are rejected
    ///      if the loan holds less. `reqBors` amounts are maximums capped at what the loan owes, which keeps a request
    ///      valid when debt has accrued or been repaid since it was made.
    ///
    ///      A borrow the loan does not hold is ignored rather than rejected, since a third party may have repaid it
    ///      since the request was made and rejecting it would let anyone invalidate a pending liquidation for dust. A
    ///      collateral the loan does not hold is treated as a position of zero, so any non-zero exact amount is
    ///      rejected, as the liquidator cannot be paid out of it, and `type(uint256).max` resolves to zero. Were the
    ///      latter rejected, a pending liquidation that seizes every collateral could be invalidated by a dust deposit,
    ///      landing before it, into a pool the loan did not hold when the request was made, since the collateral left
    ///      behind would subject the liquidation to the dust rule. Naming every pool with `type(uint256).max` sweeps
    ///      such a deposit up instead. Collateral the loan holds but the request omits is simply left alone, this
    ///      engine being partial.
    ///
    ///      Each returned array holds one entry per request, in the order requested, so a request that resolves to
    ///      nothing is returned with a zero amount for the caller to skip rather than dropped.
    function liquidate(
        ILendingCore.Loan calldata loan,
        uint256 health,
        ILendingCore.LoanPosition[] calldata reqCols,
        ILendingCore.LoanPosition[] calldata reqBors,
        ILoanEvaluator loanEvaluator
    )
        external
        view
        returns (ILendingCore.LoanPosition[] memory colsToSeize, ILendingCore.LoanPosition[] memory borsToRepay)
    {
        ILendingCore.LoanPosition[] memory remainingCols;
        ILendingCore.LoanPosition[] memory remainingBors;
        (colsToSeize, remainingCols) = _resolveSeizures(loan.collaterals, reqCols);
        (borsToRepay, remainingBors) = _resolveRepayments(loan.borrows, reqBors);

        uint256 repayValue = _checkEntitlement(colsToSeize, borsToRepay, health);

        ILendingCore.Loan memory loanAfter =
            ILendingCore.Loan({account: loan.account, collaterals: remainingCols, borrows: remainingBors});
        bool noBorrowsLeft = _isEmpty(remainingBors);
        bool noCollateralLeft = _isEmpty(remainingCols);

        /// @dev A liquidation that repays every borrow is held to the close-out threshold instead of the target. An
        ///      evaluator reports a loan with no debt at maximum health, so holding it to the target would make closing
        ///      a loan out entirely impossible. Its repayments are capped at what the loan owes, so `repayValue` is the
        ///      value of every borrow. It is exempt from the dust rule, since nothing is left to strand. Seizing every
        ///      collateral is exempt from the dust rule for the same reason: nothing is then left to pay what the loan
        ///      still owes, so there is nothing left to liquidate either way.
        if (noBorrowsLeft) { // 100 percent debt repaid
            _checkCloseOut(repayValue);
        } else { // partial tacking and its weird querks is accepted
            //@audit this is seems incorrect to me because it allows
            _checkTargetHealth(loanAfter, loanEvaluator);
            if (!noCollateralLeft) _checkDust(loanAfter);
        }
    }

    /// @notice The maximum health a liquidation may leave the loan at, with 18 decimals.
    /// @return The target health factor.
    function targetHealthFactor() external view returns (uint256) {
        return _targetHealthFactor;
    }

    /// @notice The health bounds the bonus ramps across, with 18 decimals.
    /// @return startHealth The health at or above which collaterals pay their minimum bonus.
    /// @return endHealth The health at or below which collaterals pay their maximum bonus.
    function bonusRamp() external view returns (uint256 startHealth, uint256 endHealth) {
        return (_bonusRampStartHealth, _bonusRampEndHealth);
    }

    /// @notice The value of collateral and of borrows a partial liquidation must leave the loan with, in the oracle
    ///         numeraire.
    /// @return The minimum leftover value.
    function minLeftoverValue() external view returns (uint256) {
        return _minLeftoverValue;
    }

    /// @notice The maximum value of borrows a liquidation may repay in full, in the oracle numeraire.
    /// @return The close-out threshold.
    function closeOutThreshold() external view returns (uint256) {
        return _closeOutThreshold;
    }

    /// @notice The bonus configuration of a collateral.
    /// @dev Reverts if `pool` is not configured.
    /// @param pool The pool to query.
    /// @return The pool's bonus configuration.
    function getCollateralBonus(IPool pool) external view returns (CollateralBonus memory) {
        return _getCollateralBonusStorage(pool);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "TargetHealthLiquidationEngine";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(ILiquidationEngine).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    /// @notice Whether a pool has been configured as collateral this engine can seize.
    /// @param pool The pool to query.
    /// @return True if the pool is configured, false otherwise.
    function isPoolAdded(IPool pool) public view returns (bool) {
        return _bonuses[pool].isAdded;
    }

    /// @dev Configures a pool that has never been configured before.
    /// @param pool Pool to configure.
    /// @param minBonus Bonus paid at or above the ramp's start health, with 4 decimals.
    /// @param maxBonus Bonus paid at or below the ramp's end health, with 4 decimals.
    function _addPool(IPool pool, uint16 minBonus, uint16 maxBonus) internal {
        if (isPoolAdded(pool)) revert PoolAlreadyAdded(pool);
        _checkBonusRange(minBonus, maxBonus);

        _bonuses[pool] = CollateralBonus({minBonus: minBonus, maxBonus: maxBonus, isAdded: true});

        emit PoolAdded(pool, minBonus, maxBonus);
    }

    /// @dev Validates and stores the target health factor.
    /// @param newTargetHealthFactor New target health factor with 18 decimals.
    function _updateTargetHealthFactor(uint256 newTargetHealthFactor) internal {
        if (newTargetHealthFactor < MathUtils.ONE_18_DP) revert TargetHealthFactorTooLow(newTargetHealthFactor);

        uint256 oldTargetHealthFactor = _targetHealthFactor;
        _targetHealthFactor = newTargetHealthFactor;

        emit TargetHealthFactorUpdated(oldTargetHealthFactor, newTargetHealthFactor);
    }

    /// @dev Validates and stores the bonus ramp bounds.
    /// @param newStartHealth New health at or above which collaterals pay their minimum bonus, with 18 decimals.
    /// @param newEndHealth New health at or below which collaterals pay their maximum bonus, with 18 decimals.
    function _updateBonusRamp(uint256 newStartHealth, uint256 newEndHealth) internal {
        if (newStartHealth <= newEndHealth) revert BonusRampInvalid(newStartHealth, newEndHealth);
        if (newStartHealth > MathUtils.ONE_18_DP) revert BonusRampStartTooHigh(newStartHealth);

        uint256 oldStartHealth = _bonusRampStartHealth;
        uint256 oldEndHealth = _bonusRampEndHealth;
        _bonusRampStartHealth = newStartHealth;
        _bonusRampEndHealth = newEndHealth;

        emit BonusRampUpdated(oldStartHealth, oldEndHealth, newStartHealth, newEndHealth);
    }

    /// @dev Validates and stores the minimum leftover value.
    /// @param newMinLeftoverValue New minimum leftover value in the oracle numeraire.
    function _updateMinLeftoverValue(uint256 newMinLeftoverValue) internal {
        _checkCloseOutWindow(newMinLeftoverValue, _closeOutThreshold);

        uint256 oldMinLeftoverValue = _minLeftoverValue;
        _minLeftoverValue = newMinLeftoverValue;

        emit MinLeftoverValueUpdated(oldMinLeftoverValue, newMinLeftoverValue);
    }

    /// @dev Validates and stores the close-out threshold.
    /// @param newCloseOutThreshold New close-out threshold in the oracle numeraire.
    function _updateCloseOutThreshold(uint256 newCloseOutThreshold) internal {
        _checkCloseOutWindow(_minLeftoverValue, newCloseOutThreshold);

        uint256 oldCloseOutThreshold = _closeOutThreshold;
        _closeOutThreshold = newCloseOutThreshold;

        emit CloseOutThresholdUpdated(oldCloseOutThreshold, newCloseOutThreshold);
    }

    /// @dev Returns a configured collateral's bonuses, reverting if the pool has never been configured.
    /// @param pool The pool to look up.
    /// @return collateralBonus The pool's stored bonus configuration.
    function _getCollateralBonusStorage(IPool pool) internal view returns (CollateralBonus storage collateralBonus) {
        collateralBonus = _bonuses[pool];
        if (!collateralBonus.isAdded) revert PoolUnknown(pool);
    }

    /// @dev Reverts unless a collateral's bonuses form a rising range the ramp can interpolate across.
    /// @param minBonus Bonus paid at or above the ramp's start health, with 4 decimals.
    /// @param maxBonus Bonus paid at or below the ramp's end health, with 4 decimals.
    function _checkBonusRange(uint16 minBonus, uint16 maxBonus) internal pure {
        if (minBonus > maxBonus) revert BonusRangeInvalid(minBonus, maxBonus);
    }

    /// @dev Reverts unless the close-out threshold is above the minimum leftover value, so that partial liquidations
    ///      can always bring a loan down to a size a close-out accepts.
    /// @param minLeftoverValue_ Minimum leftover value in the oracle numeraire.
    /// @param closeOutThreshold_ Close-out threshold in the oracle numeraire.
    function _checkCloseOutWindow(uint256 minLeftoverValue_, uint256 closeOutThreshold_) internal pure {
        if (closeOutThreshold_ <= minLeftoverValue_) revert CloseOutWindowEmpty(minLeftoverValue_, closeOutThreshold_);
    }

    /// @dev Reverts unless the repayment covers the collateral being seized at the bonuses ruling at `health`. Each
    ///      seizure is converted into the repayment value it consumes, `seizeValue / (1 + bonus)`, and the total
    ///      repayment must cover the total consumed. Repaying more than the seizures consume is allowed: the unclaimed
    ///      entitlement is forfeited, which costs only the liquidator.
    ///
    ///      Every rounding here runs against the liquidator, so the amounts it accepts never pay out more than the
    ///      bonus ruling at `health`: collateral is valued up, repayments are valued down, and the repayment value a
    ///      seizure consumes is rounded up.
    ///
    ///      Positions with a zero amount are skipped rather than valued. They consume and provide nothing either way.
    /// @param colsToSeize The collateral to seize.
    /// @param borsToRepay The borrows to repay.
    /// @param health The loan's health before the liquidation, which fixes the bonus each seizure earns.
    /// @return repayValue The value of the borrows to repay, rounded down.
    function _checkEntitlement(
        ILendingCore.LoanPosition[] memory colsToSeize,
        ILendingCore.LoanPosition[] memory borsToRepay,
        uint256 health
    ) private view returns (uint256 repayValue) {
        uint256 requiredValue;
        for (uint256 i; i < colsToSeize.length; ++i) {
            ILendingCore.LoanPosition memory colToSeize = colsToSeize[i];
            if (colToSeize.amount == 0) continue;

            uint256 bonus = _bonus(colToSeize.pool, health);
            requiredValue += _oracleValue(colToSeize.pool, colToSeize.amount, Math.Rounding.Ceil)
                .mulDiv(MathUtils.ONE_4_DP, MathUtils.ONE_4_DP + bonus, Math.Rounding.Ceil);
        }

        repayValue = _totalValue(borsToRepay);

        if (repayValue < requiredValue) revert InsufficientRepayment(repayValue, requiredValue);
    }

    /// @dev Reverts if a liquidation that repays every borrow closes out a loan that owes more than the close-out
    ///      threshold. Such a loan is at maximum health once it owes nothing, so the target cannot bound the
    ///      liquidation, and a smaller one might already have brought it to the target. It must instead be brought down
    ///      by partial liquidations, which the target does bound, until it owes no more than the threshold.
    /// @param borrowValue The value of the borrows the loan owes, rounded down.
    function _checkCloseOut(uint256 borrowValue) private view {
        uint256 closeOutThreshold_ = _closeOutThreshold;
        if (borrowValue > closeOutThreshold_) revert CloseOutTooLarge(borrowValue, closeOutThreshold_);
    }

    /// @dev Reverts if the liquidation would leave the loan healthier than the target. This is what bounds how much of
    ///      a loan a single liquidation may close: the more it repays, the healthier what remains.
    ///
    ///      The health is measured on the loan this engine projects rather than the one the pools will settle to, so
    ///      the two can differ by whatever a pool rounds converting the seized and repaid amounts into shares.
    /// @param loanAfter The loan as it would stand after the liquidation, which must still owe something.
    /// @param loanEvaluator The evaluator that measures the loan's health.
    function _checkTargetHealth(ILendingCore.Loan memory loanAfter, ILoanEvaluator loanEvaluator) private view {
        uint256 healthAfter = loanEvaluator.getLoanHealth(loanAfter);
        uint256 targetHealthFactor_ = _targetHealthFactor;
        if (healthAfter > targetHealthFactor_) revert TargetHealthExceeded(healthAfter, targetHealthFactor_);
    }

    /// @dev Reverts if the liquidation would leave the loan too small on either side to be worth liquidating again:
    ///      both must be left worth at least `minLeftoverValue`.
    ///
    ///      It reads the state the liquidation leaves rather than the state it changes, so a loan already below the
    ///      threshold can only be closed out, never trimmed further.
    ///
    ///      Both sides are valued down to make a borderline leftover count as dust.
    /// @param loanAfter The loan as it would stand after the liquidation, which must still hold both sides.
    function _checkDust(ILendingCore.Loan memory loanAfter) private view {
        uint256 minLeftoverValue_ = _minLeftoverValue;
        if (minLeftoverValue_ == 0) return;

        uint256 remainingCollateralValue = _totalValue(loanAfter.collaterals);
        uint256 remainingBorrowValue = _totalValue(loanAfter.borrows);

        if (remainingCollateralValue < minLeftoverValue_ || remainingBorrowValue < minLeftoverValue_) {
            revert MustNotLeaveDust(remainingCollateralValue, remainingBorrowValue);
        }
    }

    /// @dev The bonus a collateral pays at a given loan health: the collateral's minimum bonus at or above the ramp's
    ///      start health, its maximum bonus at or below the ramp's end health, and a linear interpolation between the
    ///      two in between. Rounded down, so a liquidator is never paid more than the ramp defines.
    /// @param pool The collateral being seized.
    /// @param health The loan's health before the liquidation, with 18 decimals.
    /// @return The bonus, as a fraction of the value repaid, with 4 decimals.
    function _bonus(IPool pool, uint256 health) private view returns (uint256) {
        CollateralBonus storage collateralBonus = _getCollateralBonusStorage(pool);

        uint256 startHealth = _bonusRampStartHealth;
        if (health >= startHealth) return collateralBonus.minBonus;

        uint256 endHealth = _bonusRampEndHealth;
        if (health <= endHealth) return collateralBonus.maxBonus;

        uint256 bonusRange = collateralBonus.maxBonus - collateralBonus.minBonus;
        return collateralBonus.minBonus + bonusRange.mulDiv(startHealth - health, startHealth - endHealth);
    }

    /// @dev The total value of a set of positions in the oracle numeraire, rounded down.
    /// @param positions The positions to value.
    /// @return total The summed value.
    function _totalValue(ILendingCore.LoanPosition[] memory positions) private view returns (uint256 total) {
        for (uint256 i; i < positions.length; ++i) {
            ILendingCore.LoanPosition memory position = positions[i];
            if (position.amount == 0) continue;

            total += _oracleValue(position.pool, position.amount, Math.Rounding.Floor);
        }
    }

    /// @dev Resolves the requested seizures against the collateral the loan holds. Amounts are exact:
    ///      `type(uint256).max` resolves to the whole position and anything above what the loan holds is rejected
    ///      rather than capped, so a liquidator is never handed less collateral than the amount they sized their
    ///      repayment against. A collateral the loan does not hold is treated as a position of zero, so
    ///      `type(uint256).max` resolves to nothing and any other non-zero amount is rejected.
    /// @param cols The loan's collateral positions.
    /// @param reqCols The requested collateral positions, whose amounts are exact or `type(uint256).max`.
    /// @return colsToSeize The collateral to seize, one entry per request in the order `reqCols` holds them.
    /// @return remainingCols The collateral the loan would be left holding, one entry per position in the order `cols`
    ///         holds them.
    function _resolveSeizures(ILendingCore.LoanPosition[] calldata cols, ILendingCore.LoanPosition[] calldata reqCols)
        private
        pure
        returns (ILendingCore.LoanPosition[] memory colsToSeize, ILendingCore.LoanPosition[] memory remainingCols)
    {
        if (reqCols.hasDuplicatePool()) {
            revert DuplicateRequestedCollateral();
        }

        colsToSeize = reqCols;
        remainingCols = cols;

        for (uint256 i; i < reqCols.length; ++i) {
            IPool pool = reqCols[i].pool;
            uint256 reqAmount = reqCols[i].amount;

            (bool found, uint256 index) = cols.findPosition(pool);
            uint256 colAmount = found ? cols[index].amount : 0;
            uint256 amount = reqAmount == type(uint256).max ? colAmount : reqAmount;
            if (amount > colAmount) revert InsufficientCollateral(pool, reqAmount, colAmount);

            colsToSeize[i].amount = amount;
            if (found) remainingCols[index].amount = colAmount - amount;
        }
    }

    /// @dev Resolves the requested repayments against the debt the loan owes. Amounts are maximums, capped at what the
    ///      loan owes, and a request naming a borrow the loan does not hold resolves to zero.
    /// @param bors The loan's borrow positions.
    /// @param reqBors The requested borrow positions, whose amounts are maximums.
    /// @return borsToRepay The borrows to repay, one entry per request in the order `reqBors` holds them.
    /// @return remainingBors The borrows the loan would be left owing, one entry per position in the order `bors` holds
    ///         them.
    function _resolveRepayments(ILendingCore.LoanPosition[] calldata bors, ILendingCore.LoanPosition[] calldata reqBors)
        private
        pure
        returns (ILendingCore.LoanPosition[] memory borsToRepay, ILendingCore.LoanPosition[] memory remainingBors)
    {
        if (reqBors.hasDuplicatePool()) {
            revert DuplicateRequestedBorrow();
        }

        borsToRepay = reqBors;
        remainingBors = bors;

        bool repaysAnything;

        for (uint256 i; i < reqBors.length; ++i) {
            (bool found, uint256 index) = bors.findPosition(reqBors[i].pool);
            uint256 borAmount = found ? bors[index].amount : 0;
            uint256 amount = Math.min(reqBors[i].amount, borAmount);

            borsToRepay[i].amount = amount;
            if (found) remainingBors[index].amount = borAmount - amount;

            if (amount != 0) repaysAnything = true;
        }

        if (!repaysAnything) revert NoRepayment();
    }

    /// @dev Whether a loan has been closed out on one side, i.e. none of its positions there hold anything.
    /// @param positions The positions to scan.
    /// @return True if no position holds a non-zero amount.
    function _isEmpty(ILendingCore.LoanPosition[] memory positions) private pure returns (bool) {
        for (uint256 i; i < positions.length; ++i) {
            if (positions[i].amount != 0) return false;
        }
        return true;
    }
}
```

### src/loan/FactorLoanEvaluator.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {OracleConsumer} from "../oracle-consumer/abstract/OracleConsumer.sol";
import {MathUtils} from "../lib/MathUtils.sol";
import {IPool} from "../pool/interfaces/IPool.sol";
import {ILendingCore} from "../lending-core/interfaces/ILendingCore.sol";
import {ILoanEvaluator} from "./interfaces/ILoanEvaluator.sol";
import {IVersioned} from "../interfaces/IVersioned.sol";

/// @title FactorLoanEvaluator
/// @notice Over-collateralised loan evaluator that values a loan using per-pool collateral factors (which discount
///         collateral) and borrow factors (which inflate borrows).
/// @dev Health is the ratio effectiveCollateral / effectiveBorrow scaled to 18dp: a loan is healthy while its health is
///      at least minHealthFactor, and liquidatable once health drops below 1e18.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract FactorLoanEvaluator is ILoanEvaluator, OracleConsumer {
    using Math for uint256;

    /// @notice The factors a pool's positions are valued with.
    /// @dev Collateral is discounted by `collateralFactor` and borrows are inflated by `borrowFactor`, so a riskier
    ///      pool is configured with a smaller `collateralFactor` and a larger `borrowFactor`.
    /// @param collateralFactor Collateral discount factor with 4 decimals; at most `1e4`.
    /// @param borrowFactor Borrow inflation factor with 4 decimals; at least `1e4`. Wide to make it easier to force
    ///        liquidations for a deprecated pool.
    /// @param isAdded Whether the pool has been configured.
    struct PoolFactors {
        uint16 collateralFactor;
        uint32 borrowFactor;
        bool isAdded;
    }

    /// @notice Initial factor configuration for a pool.
    /// @param pool Pool to configure.
    /// @param collateralFactor Collateral discount factor with 4 decimals.
    /// @param borrowFactor Borrow inflation factor with 4 decimals.
    struct PoolFactorConfig {
        IPool pool;
        uint16 collateralFactor;
        uint32 borrowFactor;
    }

    /// @notice Role allowed to change the minimum health factor and the pool factors.
    bytes32 public constant FACTOR_CONFIG_ROLE = keccak256("FACTOR_CONFIG_ROLE");

    uint256 private _minHealthFactor; // 18dp, >= 1e18
    mapping(IPool pool => PoolFactors) private _factors;

    /// @notice Emitted when the minimum health factor is updated.
    /// @param oldMinHealthFactor The minimum health factor before the update, with 18 decimals.
    /// @param newMinHealthFactor The minimum health factor after the update, with 18 decimals.
    event MinHealthFactorUpdated(uint256 oldMinHealthFactor, uint256 newMinHealthFactor);
    /// @notice Emitted when a pool is configured for the first time.
    /// @param pool The pool configured.
    /// @param collateralFactor The pool's collateral discount factor, with 4 decimals.
    /// @param borrowFactor The pool's borrow inflation factor, with 4 decimals.
    event PoolAdded(IPool indexed pool, uint16 collateralFactor, uint32 borrowFactor);
    /// @notice Emitted when a configured pool's collateral factor is updated.
    /// @param pool The pool updated.
    /// @param oldCollateralFactor The pool's collateral factor before the update, with 4 decimals.
    /// @param newCollateralFactor The pool's collateral factor after the update, with 4 decimals.
    event CollateralFactorUpdated(IPool indexed pool, uint16 oldCollateralFactor, uint16 newCollateralFactor);
    /// @notice Emitted when a configured pool's borrow factor is updated.
    /// @param pool The pool updated.
    /// @param oldBorrowFactor The pool's borrow factor before the update, with 4 decimals.
    /// @param newBorrowFactor The pool's borrow factor after the update, with 4 decimals.
    event BorrowFactorUpdated(IPool indexed pool, uint32 oldBorrowFactor, uint32 newBorrowFactor);

    /// @notice Thrown when configuring a pool that is already configured.
    /// @param pool The pool already configured.
    error PoolAlreadyAdded(IPool pool);
    /// @notice Thrown when a pool has no factor configuration.
    /// @param pool The pool missing a configuration.
    error PoolUnknown(IPool pool);
    /// @notice Thrown when the minimum health factor would treat an undercollateralised loan as healthy.
    /// @param healthFactor The rejected minimum health factor, with 18 decimals.
    error MinHealthFactorTooLow(uint256 healthFactor);
    /// @notice Thrown when a collateral factor would value collateral above its oracle value.
    /// @param collateralFactor The rejected collateral factor, with 4 decimals.
    error CollateralFactorTooHigh(uint16 collateralFactor);
    /// @notice Thrown when a borrow factor would value a borrow below its oracle value.
    /// @param borrowFactor The rejected borrow factor, with 4 decimals.
    error BorrowFactorTooLow(uint32 borrowFactor);

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with role members, oracle configuration, and initial pool factors.
    /// @dev Callable once per clone. Reverts atomically if any pool factor configuration is invalid.
    /// @param defaultAdmin Initial default admin role member.
    /// @param oracleUpdater Initial oracle updater role member.
    /// @param factorConfigurator Initial factor configurator role member.
    /// @param oracle_ Initial oracle.
    /// @param minHealthFactor_ Initial minimum health factor with 18 decimals.
    /// @param poolFactorConfigs Initial pool factor configurations.
    function initialize(
        address defaultAdmin,
        address oracleUpdater,
        address factorConfigurator,
        address oracle_,
        uint256 minHealthFactor_,
        PoolFactorConfig[] calldata poolFactorConfigs
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializeOracleConsumer(oracleUpdater, oracle_);

        _updateMinHealthFactor(minHealthFactor_);

        for (uint256 i; i < poolFactorConfigs.length; ++i) {
            PoolFactorConfig calldata config = poolFactorConfigs[i];
            _addPool(config.pool, config.collateralFactor, config.borrowFactor);
        }

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (factorConfigurator != address(0)) _grantRole(FACTOR_CONFIG_ROLE, factorConfigurator);
    }

    /// @notice Updates the health a loan must be at to be considered healthy.
    /// @dev Raising it widens the margin between the health a loan must be left at and the health at which it becomes
    ///      liquidatable.
    /// @param newMinHealthFactor New minimum health factor with 18 decimals; at least `1e18`.
    function updateMinHealthFactor(uint256 newMinHealthFactor) external onlyRole(FACTOR_CONFIG_ROLE) {
        _updateMinHealthFactor(newMinHealthFactor);
    }

    /// @notice Configures a pool that has never been configured before.
    /// @dev A pool must be added here, and to the oracle, before it is listed in the lending core: this evaluator
    ///      reverts rather than value a pool it does not know, so a listed pool missing from here makes every
    ///      evaluation of a loan holding it revert. Since a pool can never be removed, adding it before it can hold a
    ///      position is enough to keep every loan evaluable.
    /// @param pool Pool to configure.
    /// @param collateralFactor Collateral discount factor with 4 decimals.
    /// @param borrowFactor Borrow inflation factor with 4 decimals.
    function addPool(IPool pool, uint16 collateralFactor, uint32 borrowFactor) external onlyRole(FACTOR_CONFIG_ROLE) {
        _addPool(pool, collateralFactor, borrowFactor);
    }

    /// @notice Updates a configured pool's collateral factor.
    /// @dev Lowering it discounts the pool's collateral further, which lowers the health of every loan holding it.
    /// @param pool Pool to update.
    /// @param newCollateralFactor New collateral discount factor with 4 decimals; at most `1e4`.
    function updateCollateralFactor(IPool pool, uint16 newCollateralFactor) external onlyRole(FACTOR_CONFIG_ROLE) {
        _checkCollateralFactor(newCollateralFactor);

        PoolFactors storage poolFactors = _getPoolFactorsStorage(pool);
        uint16 oldCollateralFactor = poolFactors.collateralFactor;
        poolFactors.collateralFactor = newCollateralFactor;

        emit CollateralFactorUpdated(pool, oldCollateralFactor, newCollateralFactor);
    }

    /// @notice Updates a configured pool's borrow factor.
    /// @dev Raising it inflates the pool's borrows further, which lowers the health of every loan owing it.
    /// @param pool Pool to update.
    /// @param newBorrowFactor New borrow inflation factor with 4 decimals; at least `1e4`.
    function updateBorrowFactor(IPool pool, uint32 newBorrowFactor) external onlyRole(FACTOR_CONFIG_ROLE) {
        _checkBorrowFactor(newBorrowFactor);

        PoolFactors storage poolFactors = _getPoolFactorsStorage(pool);
        uint32 oldBorrowFactor = poolFactors.borrowFactor;
        poolFactors.borrowFactor = newBorrowFactor;

        emit BorrowFactorUpdated(pool, oldBorrowFactor, newBorrowFactor);
    }

    /// @inheritdoc ILoanEvaluator
    function isLoanHealthy(ILendingCore.Loan calldata loan) external view override returns (bool) {
        return getLoanHealth(loan) >= _minHealthFactor;
    }

    /// @inheritdoc ILoanEvaluator
    /// @dev Liquidation triggers only once the loan is under-collateralised (health < 1e18), which is below the
    ///      minHealthFactor threshold used by isLoanHealthy; the gap between the two is the safety margin.
    function isLoanLiquidatable(ILendingCore.Loan calldata loan)
        external
        view
        override
        returns (bool liquidatable, uint256 health)
    {
        health = getLoanHealth(loan);
        liquidatable = health < MathUtils.ONE_18_DP;
    }

    /// @notice The health a loan must be at to be considered healthy, with 18 decimals.
    /// @return The minimum health factor.
    function minHealthFactor() external view returns (uint256) {
        return _minHealthFactor;
    }

    /// @notice The factor configuration of a pool.
    /// @dev Reverts if `pool` is not configured.
    /// @param pool The pool to query.
    /// @return The pool's factor configuration.
    function getPoolFactors(IPool pool) external view returns (PoolFactors memory) {
        return _getPoolFactorsStorage(pool);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "FactorLoanEvaluator";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(ILoanEvaluator).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    /// @notice Whether a pool has been configured with factors this evaluator can value positions with.
    /// @param pool The pool to query.
    /// @return True if the pool is configured, false otherwise.
    function isPoolAdded(IPool pool) public view returns (bool) {
        return _factors[pool].isAdded;
    }

    /// @inheritdoc ILoanEvaluator
    /// @dev Values every leg of the loan, applying the collateral factor to collateral and the borrow factor to
    ///      borrows. Reverts if the loan holds a position in a pool this evaluator has no factors for. Every rounding
    ///      runs against the loan: collateral is valued down and borrows are valued up.
    /// @return effectiveCollateral / effectiveBorrow scaled to 18dp; type(uint256).max if no borrows.
    function getLoanHealth(ILendingCore.Loan calldata loan) public view override returns (uint256) {
        uint256 effectiveCollateral;
        uint256 collateralsLength = loan.collaterals.length;
        for (uint256 i; i < collateralsLength; ++i) {
            ILendingCore.LoanPosition calldata collateral = loan.collaterals[i];
            uint16 collateralFactor = _getPoolFactorsStorage(collateral.pool).collateralFactor;
            effectiveCollateral += _oracleValue(collateral.pool, collateral.amount, Math.Rounding.Floor)
                .mulDiv(collateralFactor, MathUtils.ONE_4_DP, Math.Rounding.Floor);
        }

        uint256 effectiveBorrow;
        uint256 borrowsLength = loan.borrows.length;
        for (uint256 i; i < borrowsLength; ++i) {
            ILendingCore.LoanPosition calldata borrow = loan.borrows[i];
            uint32 borrowFactor = _getPoolFactorsStorage(borrow.pool).borrowFactor;
            effectiveBorrow += _oracleValue(borrow.pool, borrow.amount, Math.Rounding.Ceil)
                .mulDiv(borrowFactor, MathUtils.ONE_4_DP, Math.Rounding.Ceil);
        }

        if (effectiveBorrow == 0) return type(uint256).max;
        return effectiveCollateral.mulDiv(MathUtils.ONE_18_DP, effectiveBorrow);
    }

    function _addPool(IPool pool, uint16 collateralFactor, uint32 borrowFactor) internal {
        if (isPoolAdded(pool)) revert PoolAlreadyAdded(pool);
        _checkCollateralFactor(collateralFactor);
        _checkBorrowFactor(borrowFactor);

        _factors[pool] = PoolFactors({collateralFactor: collateralFactor, borrowFactor: borrowFactor, isAdded: true});

        emit PoolAdded(pool, collateralFactor, borrowFactor);
    }

    function _updateMinHealthFactor(uint256 newMinHealthFactor) internal {
        if (newMinHealthFactor < MathUtils.ONE_18_DP) revert MinHealthFactorTooLow(newMinHealthFactor);

        uint256 oldMinHealthFactor = _minHealthFactor;
        _minHealthFactor = newMinHealthFactor;
        emit MinHealthFactorUpdated(oldMinHealthFactor, newMinHealthFactor);
    }

    function _getPoolFactorsStorage(IPool pool) internal view returns (PoolFactors storage poolFactors) {
        poolFactors = _factors[pool];
        if (!poolFactors.isAdded) revert PoolUnknown(pool);
    }

    function _checkCollateralFactor(uint16 collateralFactor) internal pure {
        if (collateralFactor > MathUtils.ONE_4_DP) revert CollateralFactorTooHigh(collateralFactor);
    }

    function _checkBorrowFactor(uint32 borrowFactor) internal pure {
        if (borrowFactor < MathUtils.ONE_4_DP) revert BorrowFactorTooLow(borrowFactor);
    }
}
```

### src/loan/NoCollateralLoanEvaluator.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {ILendingCore} from "../lending-core/interfaces/ILendingCore.sol";
import {ILoanEvaluator} from "./interfaces/ILoanEvaluator.sol";

/// @title NoCollateralLoanEvaluator
/// @notice Loan evaluator that imposes no collateral requirements: every loan is treated as having maximal health,
///         always healthy and never liquidatable.
/// @dev Intended for lending apps where borrows are uncollateralised, so the loan's collateral and borrow are ignored
///      entirely.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract NoCollateralLoanEvaluator is ILoanEvaluator, Initializable {
    /// @notice Disables initialization on the implementation contract.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a stateless clone.
    /// @dev Callable once per clone.
    function initialize() external initializer {}

    /// @inheritdoc ILoanEvaluator
    /// @return type(uint256).max, since the loan can never be undercollateralised.
    function getLoanHealth(ILendingCore.Loan calldata) external pure returns (uint256) {
        return type(uint256).max;
    }

    /// @inheritdoc ILoanEvaluator
    /// @return true always, since no collateral is required.
    function isLoanHealthy(ILendingCore.Loan calldata) external pure returns (bool) {
        return true;
    }

    /// @inheritdoc ILoanEvaluator
    /// @return liquidatable false always, since the loan can never become liquidatable.
    /// @return health type(uint256).max, since the loan can never be undercollateralised.
    function isLoanLiquidatable(ILendingCore.Loan calldata) external pure returns (bool liquidatable, uint256 health) {
        return (false, type(uint256).max);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "NoCollateralLoanEvaluator";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ILoanEvaluator).interfaceId || interfaceId == type(IVersioned).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }
}
```

### src/onlend-managed/fees/OnlendFeeRegistry.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {AccessControlEnumerable} from "@openzeppelin/contracts/access/extensions/AccessControlEnumerable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {IOnlendFeeRegistry} from "../../pool/interfaces/IOnlendFeeRegistry.sol";
import {FeeConstants} from "../../pool/lib/FeeConstants.sol";

/// @title  OnlendFeeRegistry
/// @notice Holds the fee Onlend takes from the interest pools accrue: a default configuration for every pool, and
///         overrides for specific pools.
/// @dev    Two fees make up a configuration. The fixed fee is a share of all accrued interest, taken on top of the
///         pool's retention rate. The split fee is a share of the pool's retained interest, taken from the operator's
///         cut. A pool with no override of its own falls back to the default configuration.
///
///         Deployed once by Onlend and shared by every pool; lending apps never deploy their own.
contract OnlendFeeRegistry is IOnlendFeeRegistry, AccessControlEnumerable {
    /// @notice A fee configuration override to set for a pool.
    struct PoolFeeConfig {
        /// @notice Pool the override applies to.
        address pool;
        /// @notice Share of all accrued interest taken on top of the pool's retention, in bps.
        uint16 fixedFeeBps;
        /// @notice Share of the pool's retained interest taken from the operator's cut, in bps.
        uint16 splitFeeBps;
    }

    /// @notice A pool's own fee configuration, as stored.
    struct StoredPoolFeeConfig {
        /// @notice Whether the override applies; when unset the pool uses the default configuration.
        bool isSet;
        /// @notice Share of all accrued interest taken on top of the pool's retention, in bps.
        uint16 fixedFeeBps;
        /// @notice Share of the pool's retained interest taken from the operator's cut, in bps.
        uint16 splitFeeBps;
    }

    /// @notice Role allowed to set the default and per-pool fee configurations and the fee recipient.
    bytes32 public constant FEE_CONFIG_ROLE = keccak256("FEE_CONFIG_ROLE");

    /// @notice Default fixed fee applied to pools with no override, in bps.
    uint16 private _defaultFixedFeeBps;
    /// @notice Default split fee applied to pools with no override, in bps.
    uint16 private _defaultSplitFeeBps;
    /// @notice Per-pool fee configuration overrides, keyed by pool address.
    mapping(address pool => StoredPoolFeeConfig) private _poolFeeConfigs;
    /// @notice Account Onlend's fee shares are minted to.
    address private _feeRecipient;

    /// @notice Emitted when the default fee configuration is set.
    /// @param  fixedFeeBps New default fixed fee, in bps.
    /// @param  splitFeeBps New default split fee, in bps.
    event DefaultFeeConfigSet(uint16 fixedFeeBps, uint16 splitFeeBps);
    /// @notice Emitted when a pool's fee configuration override is set.
    /// @param  pool        Pool the override applies to.
    /// @param  fixedFeeBps New fixed fee for `pool`, in bps.
    /// @param  splitFeeBps New split fee for `pool`, in bps.
    event PoolFeeConfigSet(address indexed pool, uint16 fixedFeeBps, uint16 splitFeeBps);
    /// @notice Emitted when a pool's fee configuration override is removed.
    /// @param  pool Pool that now falls back to the default configuration.
    event PoolFeeConfigRemoved(address indexed pool);
    /// @notice Emitted when the fee recipient is set.
    /// @param  feeRecipient New fee recipient.
    event FeeRecipientSet(address indexed feeRecipient);

    /// @notice Reverts when a fixed fee exceeds 100%.
    /// @param  fixedFeeBps Invalid fixed fee, in bps.
    error FixedFeeTooHigh(uint16 fixedFeeBps);
    /// @notice Reverts when a split fee exceeds 100%.
    /// @param  splitFeeBps Invalid split fee, in bps.
    error SplitFeeTooHigh(uint16 splitFeeBps);
    /// @notice Reverts when the fee recipient is the zero address.
    error InvalidFeeRecipient();
    /// @notice Reverts when removing an override from a pool that has none.
    /// @param  pool Pool with no override.
    error PoolFeeConfigNotSet(address pool);

    /// @param  defaultAdmin       Initial default admin role member.
    /// @param  feeConfigurator    Initial fee configurator role member.
    /// @param  defaultFixedFeeBps Initial default fixed fee, in bps.
    /// @param  defaultSplitFeeBps Initial default split fee, in bps.
    /// @param  feeRecipient_      Initial fee recipient.
    constructor(
        address defaultAdmin,
        address feeConfigurator,
        uint16 defaultFixedFeeBps,
        uint16 defaultSplitFeeBps,
        address feeRecipient_
    ) {
        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (feeConfigurator != address(0)) _grantRole(FEE_CONFIG_ROLE, feeConfigurator);

        _setDefaultFeeConfig(defaultFixedFeeBps, defaultSplitFeeBps);
        _setFeeRecipient(feeRecipient_);
    }

    /// @notice Sets the fee configuration applied to pools with no override.
    /// @param  fixedFeeBps New default fixed fee, in bps.
    /// @param  splitFeeBps New default split fee, in bps.
    function setDefaultFeeConfig(uint16 fixedFeeBps, uint16 splitFeeBps) external onlyRole(FEE_CONFIG_ROLE) {
        _setDefaultFeeConfig(fixedFeeBps, splitFeeBps);
    }

    /// @notice Sets fee configuration overrides for pools, replacing any they already have.
    /// @dev    Reverts the whole batch if any fee is invalid. A pool listed more than once takes its last entry.
    /// @param  configs Pool fee configuration overrides to set.
    function setPoolFeeConfigs(PoolFeeConfig[] calldata configs) external onlyRole(FEE_CONFIG_ROLE) {
        for (uint256 i; i < configs.length; i++) {
            PoolFeeConfig calldata config = configs[i];
            _validateFeeConfig(config.fixedFeeBps, config.splitFeeBps);

            _poolFeeConfigs[config.pool] =
                StoredPoolFeeConfig({isSet: true, fixedFeeBps: config.fixedFeeBps, splitFeeBps: config.splitFeeBps});

            emit PoolFeeConfigSet(config.pool, config.fixedFeeBps, config.splitFeeBps);
        }
    }

    /// @notice Removes pools' fee configuration overrides so they fall back to the default configuration.
    /// @dev    Reverts the whole batch if any pool has no override, including a pool listed more than once.
    /// @param  pools Pools to remove the override from.
    function removePoolFeeConfigs(address[] calldata pools) external onlyRole(FEE_CONFIG_ROLE) {
        for (uint256 i; i < pools.length; i++) {
            address pool = pools[i];
            if (!_poolFeeConfigs[pool].isSet) revert PoolFeeConfigNotSet(pool);

            delete _poolFeeConfigs[pool];

            emit PoolFeeConfigRemoved(pool);
        }
    }

    /// @notice Sets the account Onlend's fee shares are minted to.
    /// @param  feeRecipient_ New fee recipient.
    function setFeeRecipient(address feeRecipient_) external onlyRole(FEE_CONFIG_ROLE) {
        _setFeeRecipient(feeRecipient_);
    }

    /// @inheritdoc IOnlendFeeRegistry
    /// @dev    A pool with no override of its own falls back to the default configuration.
    function feeConfig(address pool)
        external
        view
        override(IOnlendFeeRegistry)
        returns (uint16 fixedFeeBps, uint16 splitFeeBps)
    {
        StoredPoolFeeConfig storage poolConfig = _poolFeeConfigs[pool];
        if (poolConfig.isSet) return (poolConfig.fixedFeeBps, poolConfig.splitFeeBps);
        return (_defaultFixedFeeBps, _defaultSplitFeeBps);
    }

    /// @notice Returns the fee configuration applied to pools with no override.
    /// @return fixedFeeBps Default fixed fee, in bps.
    /// @return splitFeeBps Default split fee, in bps.
    function defaultFeeConfig() external view returns (uint16 fixedFeeBps, uint16 splitFeeBps) {
        return (_defaultFixedFeeBps, _defaultSplitFeeBps);
    }

    /// @notice Returns whether a pool has a fee configuration override.
    /// @param  pool Pool to query.
    /// @return True if `pool` has an override.
    function hasPoolFeeConfig(address pool) external view returns (bool) {
        return _poolFeeConfigs[pool].isSet;
    }

    /// @inheritdoc IOnlendFeeRegistry
    function feeRecipient() external view override(IOnlendFeeRegistry) returns (address) {
        return _feeRecipient;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "OnlendFeeRegistry";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(AccessControlEnumerable, IERC165)
        returns (bool)
    {
        return interfaceId == type(IOnlendFeeRegistry).interfaceId || interfaceId == type(IVersioned).interfaceId
            || AccessControlEnumerable.supportsInterface(interfaceId);
    }

    function _setDefaultFeeConfig(uint16 fixedFeeBps, uint16 splitFeeBps) internal {
        _validateFeeConfig(fixedFeeBps, splitFeeBps);

        _defaultFixedFeeBps = fixedFeeBps;
        _defaultSplitFeeBps = splitFeeBps;

        emit DefaultFeeConfigSet(fixedFeeBps, splitFeeBps);
    }

    function _setFeeRecipient(address feeRecipient_) internal {
        if (feeRecipient_ == address(0)) revert InvalidFeeRecipient();

        _feeRecipient = feeRecipient_;

        emit FeeRecipientSet(feeRecipient_);
    }

    function _validateFeeConfig(uint16 fixedFeeBps, uint16 splitFeeBps) internal pure {
        if (fixedFeeBps > FeeConstants.MAX_FEE_BPS) revert FixedFeeTooHigh(fixedFeeBps);
        if (splitFeeBps > FeeConstants.MAX_FEE_BPS) revert SplitFeeTooHigh(splitFeeBps);
    }
}
```

### src/onlend-managed/yield/FeedYieldAdapter.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {IAggregatorV3} from "../../oracle/node-manager/interfaces/external/IAggregatorV3.sol";
import {IYieldAdapter} from "../../pool/irm/interfaces/IYieldAdapter.sol";

/// @title  FeedYieldAdapter
/// @notice Reports an APR published off-chain through an `AggregatorV3Interface` feed.
/// @dev    The feed's answer is the APR itself, `answer / 10 ** aprDecimals`, scaled here to 18dp. The publisher has
///         already measured it, so no lookback window applies and the only valid window is zero.
///
///         Deployed once per feed by Onlend and shared by every lending app that tracks it.
///
///         Security considerations, all on the operator choosing the feed:
///         - Trusted publisher: the APR is whatever the publisher last wrote rather than a value derived on-chain, so
///           the feed is trusted as much as its publisher and whoever controls its proxy.
///         - Units: the feed must report an APR, not an APY or a price. `aprDecimals` is fixed at deployment, so a feed
///           that later changes its decimals or units is misreported until a new adapter replaces this one.
///         - Availability: the feed is read on every call, and its reverts are bubbled up.
contract FeedYieldAdapter is IYieldAdapter {
    /// @notice Decimal places of the reported APR.
    uint8 private constant PRECISION = 18;

    /// @notice Feed the APR is read from.
    IAggregatorV3 public immutable FEED;
    /// @notice Decimal places of the feed's answer as a fraction of one, e.g. 10 for a percentage with 8 decimals.
    uint8 public immutable APR_DECIMALS;

    /// @dev    Reads the APR once, so deployment reverts if the feed reverts, returns data that does not decode, or
    ///         reports an answer `aprDecimals_` cannot scale. This does not guarantee later behaviour.
    /// @param  feed_        Feed the APR is read from.
    /// @param  aprDecimals_ Decimal places of the feed's answer as a fraction of one, e.g. 10 for a percentage with 8
    ///                      decimals.
    constructor(IAggregatorV3 feed_, uint8 aprDecimals_) {
        FEED = feed_;
        APR_DECIMALS = aprDecimals_;

        _apr();
    }

    /// @inheritdoc IYieldAdapter
    /// @dev    `window` is ignored. See `_apr` for scaling, rounding and reverts.
    function apr(uint256) external view override(IYieldAdapter) returns (int256 apr_, uint256 updatedAt) {
        return _apr();
    }

    /// @inheritdoc IYieldAdapter
    /// @dev    Only a zero window is valid, since the publisher has already measured the APR.
    function isValidWindow(uint256 window) external pure override(IYieldAdapter) returns (bool) {
        return window == 0;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "FeedYieldAdapter";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override(IERC165) returns (bool) {
        return interfaceId == type(IYieldAdapter).interfaceId || interfaceId == type(IVersioned).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Returns the feed's latest answer scaled to 18dp, and when it was updated.
    /// @dev    `roundId`, `startedAt` and `answeredInRound` are ignored, since their meaning varies between publishers.
    ///         `updatedAt` is returned unchanged, including zero for an incomplete round. Scaling down rounds toward
    ///         zero. Reverts if `aprDecimals` exceeds 94, since the divisor no longer fits in an `int256`, or if
    ///         scaling up overflows. Reverts from the feed are bubbled up.
    /// @return apr_      APR, scaled to 18dp.
    /// @return updatedAt Timestamp the feed's latest answer was updated at.
    function _apr() private view returns (int256 apr_, uint256 updatedAt) {
        int256 answer;
        (, answer,, updatedAt,) = FEED.latestRoundData();

        /// @dev The multiplier's cast cannot fail: it is at most `10 ** 18`.
        apr_ = APR_DECIMALS > PRECISION
            ? answer / SafeCast.toInt256(10 ** (APR_DECIMALS - PRECISION))
            : answer * SafeCast.toInt256(10 ** (PRECISION - APR_DECIMALS));
    }
}
```

### src/onlend-managed/yield/IndexYieldAdapter.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {Packing} from "@openzeppelin/contracts/utils/Packing.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {CircularBuffer} from "@openzeppelin/contracts/utils/structs/CircularBuffer.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {MathUtils} from "../../lib/MathUtils.sol";
import {IYieldAdapter} from "../../pool/irm/interfaces/IYieldAdapter.sol";

/// @title  IndexYieldAdapter
/// @notice Reports the APR implied by the growth of an on-chain index over a caller-chosen lookback window, such as an
///         ERC-4626 vault's assets per share, wstETH's stETH per token, or an Aave reserve's income index from
///         `getReserveNormalizedIncome`, which grows at its supply rate.
/// @dev    The source reports only its current level, so the adapter records its history: anyone can checkpoint the
///         index, at most once per `MIN_SPACING`, into a ring buffer of fixed capacity. The APR is measured between
///         stored checkpoints only and the source is never read when reporting it, so a source that starts reverting
///         stops new checkpoints but leaves the recorded history readable.
///
///         Capacity and minimum spacing are fixed at deployment and set the envelope of windows the adapter can serve:
///         at least `MIN_SPACING`, and at most `(capacity - 1) * MIN_SPACING`, the shortest span a full buffer can
///         cover.
///
///         Deployed once per source by Onlend and shared by every lending app that tracks it.
///
///         Security considerations, all on the operator choosing the source:
///         - Spikes: any jump in the index, such as a donation or a rewards drop, is indistinguishable from accrued
///           yield and is reported as such until it leaves the window. Whether one is possible depends on the source:
///           some count transferred-in assets immediately, while others vest rewards over time or ignore donations.
///         - Read-only reentrancy: some sources report an inconsistent index while one of their own operations is in
///           progress. Only use sources whose index is consistent whenever it can be read.
///         - Precision: the index is recorded as returned, so the call must return enough digits for growth over one
///           `MIN_SPACING` to register, e.g. `convertToAssets(1e30)` rather than one whole share of a 6-decimal vault.
///         - Liveness: checkpoints are only recorded when someone calls `poke`, so the reported APR is only as fresh as
///           the most recent call.
contract IndexYieldAdapter is IYieldAdapter {
    using CircularBuffer for CircularBuffer.Bytes32CircularBuffer;

    /// @notice Contract the index is read from.
    address public immutable TARGET;
    /// @notice Minimum time between checkpoints, in seconds.
    uint256 public immutable MIN_SPACING;

    /// @notice Calldata of the static call that returns the index, ABI-encoded as a single `uint256`.
    bytes private _callData;
    /// @notice Recorded checkpoints, each packing a `uint48` timestamp followed by a `uint128` index.
    CircularBuffer.Bytes32CircularBuffer private _checkpoints;

    /// @notice Emitted when a checkpoint is recorded.
    /// @param  timestamp Time the index was read at.
    /// @param  index     Index read from the source.
    event Checkpointed(uint48 timestamp, uint128 index);

    /// @notice Reverts when the capacity cannot hold two checkpoints to measure between.
    /// @param  capacity Invalid capacity.
    error InvalidCapacity(uint256 capacity);
    /// @notice Reverts when the minimum spacing between checkpoints is zero.
    error InvalidMinSpacing();
    /// @notice Reverts when the source reports a zero index, which no growth can be measured from.
    error ZeroIndex();

    /// @dev    Records the first checkpoint, so deployment reverts if the source cannot be read.
    /// @param  target_     Contract the index is read from.
    /// @param  callData_   Calldata of the static call that returns the index, ABI-encoded as a single `uint256`.
    /// @param  capacity_   Number of checkpoints kept; the oldest is overwritten once full.
    /// @param  minSpacing_ Minimum time between checkpoints, in seconds.
    constructor(address target_, bytes memory callData_, uint256 capacity_, uint256 minSpacing_) {
        if (capacity_ < 2) revert InvalidCapacity(capacity_);
        if (minSpacing_ == 0) revert InvalidMinSpacing();

        TARGET = target_;
        MIN_SPACING = minSpacing_;
        _callData = callData_;
        _checkpoints.setup(capacity_);

        _record();
    }

    /// @notice Records the current index as the newest checkpoint, once `MIN_SPACING` has passed since the last one.
    /// @dev    Permissionless. Returns false without reading the source when called too early, so it can be called
    ///         opportunistically. Reverts if the source cannot be read, as described in `_record`.
    /// @return recorded True if a checkpoint was recorded.
    function poke() external returns (bool recorded) {
        (uint48 latestTimestamp,) = _unpack(_checkpoints.last(0));
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp - latestTimestamp < MIN_SPACING) return false;

        _record();

        return true;
    }

    /// @inheritdoc IYieldAdapter
    /// @dev    Valid windows run from `MIN_SPACING` up to `(capacity - 1) * MIN_SPACING`, the shortest span a full
    ///         buffer can cover. The upper bound is checked as `ceil(window / MIN_SPACING) < capacity`, which is
    ///         equivalent and cannot overflow.
    function isValidWindow(uint256 window) external view override(IYieldAdapter) returns (bool) {
        return window >= MIN_SPACING && Math.ceilDiv(window, MIN_SPACING) < _checkpoints.length();
    }

    /// @inheritdoc IYieldAdapter
    /// @dev    Measured from the newest checkpoint back to the newest checkpoint at least `window` older than it, over
    ///         the time between the two, which is at least `window`. Returns `(0, 0)` while no checkpoint is old
    ///         enough, such as shortly after deployment. Rounds toward zero and never reverts.
    function apr(uint256 window) external view override(IYieldAdapter) returns (int256 apr_, uint256 updatedAt) {
        (uint48 newestTimestamp, uint128 newestIndex) = _unpack(_checkpoints.last(0));
        if (window > newestTimestamp) return (0, 0);

        (bool found, uint48 oldTimestamp, uint128 oldIndex) =
            _newestCheckpointAtOrBefore(newestTimestamp - window, window);
        if (!found) return (0, 0);

        /// @dev Cannot overflow: the index change is below `2 ** 128` in magnitude and the scale below `2 ** 85`.
        ///      Cannot divide by zero: no zero index is recorded, and the old checkpoint is at least `MIN_SPACING`
        ///      older.
        apr_ = (SafeCast.toInt256(newestIndex) - SafeCast.toInt256(oldIndex))
            * SafeCast.toInt256(MathUtils.ONE_18_DP * MathUtils.SECONDS_IN_YEAR)
            / SafeCast.toInt256(uint256(oldIndex) * (newestTimestamp - oldTimestamp));
        updatedAt = newestTimestamp;
    }

    /// @notice Returns the calldata of the static call that returns the index.
    /// @return Calldata sent to `TARGET`.
    function callData() external view returns (bytes memory) {
        return _callData;
    }

    /// @notice Returns the number of checkpoints kept before the oldest is overwritten.
    /// @return Buffer capacity.
    function capacity() external view returns (uint256) {
        return _checkpoints.length();
    }

    /// @notice Returns the number of checkpoints currently recorded.
    /// @return Checkpoint count, at most `capacity()`.
    function checkpointCount() external view returns (uint256) {
        return _checkpoints.count();
    }

    /// @notice Returns a recorded checkpoint, counting back from the newest.
    /// @dev    Reverts with an out-of-bounds panic if `i` is not below `checkpointCount()`.
    /// @param  i Position from the newest checkpoint, which is zero.
    /// @return timestamp Time the index was read at.
    /// @return index     Index read from the source.
    function checkpoint(uint256 i) external view returns (uint48 timestamp, uint128 index) {
        return _unpack(_checkpoints.last(i));
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "IndexYieldAdapter";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override(IERC165) returns (bool) {
        return interfaceId == type(IYieldAdapter).interfaceId || interfaceId == type(IVersioned).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Reads the index from the source and records it as the newest checkpoint.
    /// @dev    Reverts if the target has no code, the call reverts, its return data does not decode as a `uint256`, or
    ///         the index exceeds `type(uint128).max` or is zero.
    function _record() private {
        uint128 index = SafeCast.toUint128(abi.decode(Address.functionStaticCall(TARGET, _callData), (uint256)));
        if (index == 0) revert ZeroIndex();

        uint48 timestamp = SafeCast.toUint48(block.timestamp);
        _checkpoints.push(_pack(timestamp, index));

        emit Checkpointed(timestamp, index);
    }

    /// @notice Returns the newest checkpoint, other than the newest overall, recorded at or before a cutoff.
    /// @dev    Binary searches the buffer, whose timestamps strictly decrease from newest to oldest. Skipping the
    ///         newest checkpoint keeps the found one at least `MIN_SPACING` older than it. Checkpoints are at least
    ///         `MIN_SPACING` apart, so the one `ceil(window / MIN_SPACING)` positions back is always at or before the
    ///         cutoff, and nothing older is searched.
    /// @param  cutoff Latest timestamp the checkpoint may have.
    /// @param  window Time between the newest checkpoint and `cutoff`, in seconds.
    /// @return found     True if such a checkpoint is recorded.
    /// @return timestamp Time its index was read at; zero if not found.
    /// @return index     Its index; zero if not found.
    function _newestCheckpointAtOrBefore(uint256 cutoff, uint256 window)
        private
        view
        returns (bool found, uint48 timestamp, uint128 index)
    {
        uint256 end = Math.min(_checkpoints.count(), Math.ceilDiv(window, MIN_SPACING) + 1);
        uint256 low = 1;
        uint256 high = end;

        while (low < high) {
            uint256 mid = Math.average(low, high);
            (uint48 midTimestamp,) = _unpack(_checkpoints.last(mid));
            if (midTimestamp <= cutoff) high = mid;
            else low = mid + 1;
        }

        /// @dev The search always ends with `low == high`, and only reaches `end` when no searched checkpoint is at or
        ///      before the cutoff.
        if (low == end) return (false, 0, 0);

        (timestamp, index) = _unpack(_checkpoints.last(low));
        found = true;
    }

    /// @notice Packs a checkpoint into a buffer entry.
    /// @param  timestamp Time the index was read at.
    /// @param  index     Index read from the source.
    /// @return Buffer entry.
    function _pack(uint48 timestamp, uint128 index) private pure returns (bytes32) {
        return bytes32(Packing.pack_6_16(bytes6(timestamp), bytes16(index)));
    }

    /// @notice Unpacks a buffer entry into a checkpoint.
    /// @param  entry Buffer entry.
    /// @return timestamp Time the index was read at.
    /// @return index     Index read from the source.
    function _unpack(bytes32 entry) private pure returns (uint48 timestamp, uint128 index) {
        timestamp = uint48(Packing.extract_32_6(entry, 0));
        index = uint128(Packing.extract_32_16(entry, 6));
    }
}
```

### src/oracle-consumer/abstract/OracleConsumer.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IOracle} from "../../oracle/interfaces/IOracle.sol";
import {IPool} from "../../pool/interfaces/IPool.sol";

/// @title OracleConsumer
/// @notice Abstract contract that lets inheriting contracts configure an oracle and value pool amounts with it.
/// @dev Provides an internal initializer for EIP-1167-compatible inheriting contracts.
abstract contract OracleConsumer is AccessControlEnumerableUpgradeable {
    using Math for uint256;

    /// @notice Role allowed to update the oracle.
    bytes32 public constant ORACLE_UPDATER_ROLE = keccak256("ORACLE_UPDATER_ROLE");

    IOracle private _oracle;

    /// @notice Emitted when the oracle is updated.
    /// @param oldOracle Previous oracle.
    /// @param newOracle New oracle.
    event OracleUpdated(address indexed oldOracle, address indexed newOracle);

    /// @notice Reverts when an oracle does not support `IOracle`.
    /// @param oracle Invalid oracle address.
    error InvalidOracle(address oracle);

    /// @notice Initializes OracleConsumer state for an inheriting contract.
    /// @dev Must be called from the inheriting contract's initializer, which is also responsible for initializing
    ///      access control and granting `DEFAULT_ADMIN_ROLE`.
    /// @param oracleUpdater Initial oracle updater role member.
    /// @param initialOracle Initial oracle; must support `IOracle`.
    function _initializeOracleConsumer(address oracleUpdater, address initialOracle) internal onlyInitializing {
        _updateOracle(initialOracle);

        if (oracleUpdater != address(0)) _grantRole(ORACLE_UPDATER_ROLE, oracleUpdater);
    }

    /// @notice Updates the oracle used for valuation.
    /// @dev Reverts if `newOracle` does not support `IOracle`, so the oracle can never be unset.
    /// @param newOracle New oracle.
    function updateOracle(address newOracle) external onlyRole(ORACLE_UPDATER_ROLE) {
        _updateOracle(newOracle);
    }

    /// @notice Returns the configured oracle address.
    /// @return Configured oracle address.
    function oracle() external view returns (address) {
        return address(_oracle);
    }

    function _updateOracle(address newOracle) internal {
        if (!ERC165Checker.supportsInterface(newOracle, type(IOracle).interfaceId)) revert InvalidOracle(newOracle);

        address oldOracle = address(_oracle);
        _oracle = IOracle(newOracle);
        emit OracleUpdated(oldOracle, newOracle);
    }

    /// @notice Converts an amount of a pool's underlying asset into the oracle numeraire.
    /// @dev Assumes IOracle.PriceFeed.price is the value of one whole unit of the underlying asset scaled by 18
    ///      decimals, and PriceFeed.assetDecimals is that asset's decimals, so the returned value is in the oracle
    ///      numeraire scaled by 18 decimals.
    /// @param pool Pool associated with the amount.
    /// @param amount Amount in the pool's underlying asset base units.
    /// @param rounding Rounding direction applied to the conversion.
    /// @return Converted value in the oracle numeraire, scaled by 18 decimals.
    //@audit from where prices are coming? no stale checks?
    function _oracleValue(IPool pool, uint256 amount, Math.Rounding rounding) internal view returns (uint256) {
        IOracle.PriceFeed memory priceFeed = _oracle.getPrice(pool);
        return amount.mulDiv(priceFeed.price, 10 ** priceFeed.assetDecimals, rounding);
    }
}
```

### src/oracle/node-manager/NodeManager.sol
```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {AggregatorV3Node} from "./lib/nodes/AggregatorV3Node.sol";
import {ConstantNode} from "./lib/nodes/ConstantNode.sol";
import {ExternalNode} from "./lib/nodes/ExternalNode.sol";
import {PriceDeviationCircuitBreakerNode} from "./lib/nodes/PriceDeviationCircuitBreakerNode.sol";
import {ReducerNode} from "./lib/nodes/ReducerNode.sol";
import {SequencerUptimeNode} from "./lib/nodes/SequencerUptimeNode.sol";
import {StalenessCircuitBreakerNode} from "./lib/nodes/StalenessCircuitBreakerNode.sol";
import {VaultSharePriceNode} from "./lib/nodes/VaultSharePriceNode.sol";
import {NodeDefinition} from "./lib/NodeDefinition.sol";
import {NodeOutput} from "./lib/NodeOutput.sol";
import {INodeManager} from "./interfaces/INodeManager.sol";
import {IVersioned} from "../../interfaces/IVersioned.sol";

/// @title  NodeManager
/// @notice Permissionless registry and processor for oracle feed nodes.
/// @dev    Implementation for EIP-1167 clones; initial nodes are registered via `initialize`.
contract NodeManager is INodeManager, Initializable {
    /// @notice Disables initialization on the implementation contract.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone by registering its initial node definitions.
    /// @dev Reverts atomically if any node definition cannot be registered.
    /// @param nodes Initial node definitions to register.
    function initialize(NodeDefinition.Data[] calldata nodes) external initializer {
        for (uint256 i; i < nodes.length; ++i) {
            _registerNode(nodes[i]);
        }
    }

    /// @inheritdoc INodeManager
    function registerNode(NodeDefinition.NodeType nodeType, bytes calldata parameters, bytes32[] calldata parents)
        external
        override
        returns (bytes32 nodeId)
    {
        NodeDefinition.Data memory nodeDefinition =
            NodeDefinition.Data({nodeType: nodeType, parameters: parameters, parents: parents});
        return _registerNode(nodeDefinition);
    }

    /// @inheritdoc INodeManager
    function isNodeRegistered(bytes32 nodeId) external view override returns (bool) {
        return _isNodeRegistered(nodeId);
    }

    /// @inheritdoc INodeManager
    function process(bytes32 nodeId) external view override returns (NodeOutput.Data memory node) {
        if (!_isNodeRegistered(nodeId)) revert NodeNotRegistered(nodeId);
        return _process(nodeId);
    }

    /// @inheritdoc INodeManager
    function getNodeId(NodeDefinition.NodeType nodeType, bytes calldata parameters, bytes32[] calldata parents)
        external
        pure
        override
        returns (bytes32 nodeId)
    {
        NodeDefinition.Data memory nodeDefinition =
            NodeDefinition.Data({parents: parents, nodeType: nodeType, parameters: parameters});

        return NodeDefinition.getId(nodeDefinition);
    }

    /// @inheritdoc INodeManager
    function getNode(bytes32 nodeId) external pure override returns (NodeDefinition.Data memory node) {
        return NodeDefinition.load(nodeId);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure override returns (string memory) {
        return "NodeManager";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure override returns (string memory) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public pure override(IERC165) returns (bool) {
        return interfaceId == type(INodeManager).interfaceId || interfaceId == type(IVersioned).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Registers a new node.
    /// @param  nodeDefinition  The definition of the node to register.
    /// @return nodeId          The ID of the registered node.
    function _registerNode(NodeDefinition.Data memory nodeDefinition) internal returns (bytes32 nodeId) {
        /// @dev Get the ID of the node definition
        nodeId = NodeDefinition.getId(nodeDefinition);

        /// @dev Check if the node is already registered
        if (_isNodeRegistered(nodeId)) {
            revert NodeAlreadyRegistered(nodeId);
        }

        /// @dev Check if the node definition is valid
        if (!_isValidNodeDefinition(nodeDefinition)) {
            revert InvalidNodeDefinition(nodeDefinition);
        }

        /// @dev Check if each parent node is registered
        for (uint256 i; i < nodeDefinition.parents.length; ++i) {
            if (!_isNodeRegistered(nodeDefinition.parents[i])) {
                revert NodeNotRegistered(nodeDefinition.parents[i]);
            }
        }

        /// @dev Create the node saving the node definition in the storage and emit the NodeRegistered event
        (, nodeId) = NodeDefinition.create(nodeDefinition);
        emit NodeRegistered(nodeId, nodeDefinition.nodeType, nodeDefinition.parameters, nodeDefinition.parents);
    }

    /// @notice Processes a node.
    /// @param  nodeId  The ID of the node to process.
    /// @return node    The output of the processed node.
    function _process(bytes32 nodeId) internal view returns (NodeOutput.Data memory node) {
        /// @dev Load the node definition
        NodeDefinition.Data memory nodeDefinition = NodeDefinition.load(nodeId);

        /// @dev Process the node based on its type
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.CONSTANT) {
            return ConstantNode.process(nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.STALENESS_CIRCUIT_BREAKER) {
            return StalenessCircuitBreakerNode.process(_processParents(nodeDefinition), nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.REDUCER) {
            return ReducerNode.process(_processParents(nodeDefinition), nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.PRICE_DEVIATION_CIRCUIT_BREAKER) {
            return PriceDeviationCircuitBreakerNode.process(_processParents(nodeDefinition), nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.AGGREGATOR_V3) {
            return AggregatorV3Node.process(nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.VAULT_SHARE_PRICE) {
            return VaultSharePriceNode.process(_processParents(nodeDefinition), nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.SEQUENCER_UPTIME) {
            return SequencerUptimeNode.process(_processParents(nodeDefinition), nodeDefinition.parameters);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.EXTERNAL) {
            return ExternalNode.process(_processParents(nodeDefinition), nodeDefinition.parameters);
        }
        /// @dev If the node type is not recognized, revert
        revert UnprocessableNode(nodeId);
    }

    /// @notice Checks if a node is registered.
    /// @param  nodeId  The ID of the node to check.
    /// @return         A boolean indicating whether the node is registered.
    function _isNodeRegistered(bytes32 nodeId) internal view returns (bool) {
        /// @dev Load the node definition and check if its type is not NONE
        return NodeDefinition.load(nodeId).nodeType != NodeDefinition.NodeType.NONE;
    }

    /// @notice Checks if a node definition is valid.
    /// @param  nodeDefinition  The node definition to check.
    /// @return                 A boolean indicating whether the node definition is valid.
    function _isValidNodeDefinition(NodeDefinition.Data memory nodeDefinition) internal view returns (bool) {
        /// @dev Check the node type and call the corresponding isValid function
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.CONSTANT) {
            return ConstantNode.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.STALENESS_CIRCUIT_BREAKER) {
            return StalenessCircuitBreakerNode.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.REDUCER) {
            return ReducerNode.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.PRICE_DEVIATION_CIRCUIT_BREAKER) {
            return PriceDeviationCircuitBreakerNode.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.AGGREGATOR_V3) {
            return AggregatorV3Node.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.VAULT_SHARE_PRICE) {
            return VaultSharePriceNode.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.SEQUENCER_UPTIME) {
            return SequencerUptimeNode.isValid(nodeDefinition);
        }
        if (nodeDefinition.nodeType == NodeDefinition.NodeType.EXTERNAL) {
            return ExternalNode.isValid(nodeDefinition);
        }
        /// @dev If the node type is not recognized, return false
        return false;
    }

    /// @notice Processes the parent nodes of a node.
    /// @param  nodeDefinition     The definition of the node whose parents to process.
    /// @return parentNodeOutputs  The outputs of the processed parent nodes, in parent order.
    function _processParents(NodeDefinition.Data memory nodeDefinition)
        private
        view
        returns (NodeOutput.Data[] memory parentNodeOutputs)
    {
        parentNodeOutputs = new NodeOutput.Data[](nodeDefinition.parents.length);
        for (uint256 i; i < nodeDefinition.parents.length; ++i) {
            parentNodeOutputs[i] = _process(nodeDefinition.parents[i]);
        }
    }
}
```

### src/oracle/NodeOracle.sol
```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

import {IPool} from "../pool/interfaces/IPool.sol";
import {INodeManager} from "./node-manager/interfaces/INodeManager.sol";
import {NodeOutput} from "./node-manager/lib/NodeOutput.sol";
import {IVersioned} from "../interfaces/IVersioned.sol";
import {IOracle} from "./interfaces/IOracle.sol";
import {INodeOracle} from "./interfaces/INodeOracle.sol";

/// @title  NodeOracle
/// @notice Maps pools to oracle nodes and resolves their prices via the node manager.
/// @dev    Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract NodeOracle is INodeOracle, AccessControlEnumerableUpgradeable {
    /// @notice Initial node configuration for a pool.
    /// @param  pool           Pool the configuration applies to
    /// @param  nodeId         Identifier of the node in the node manager
    /// @param  assetDecimals  Decimals of the pool's underlying asset
    struct PoolNodeConfig {
        address pool;
        bytes32 nodeId;
        uint8 assetDecimals;
    }

    /// @notice Role allowed to configure the node manager and pool nodes.
    bytes32 public constant NODE_UPDATER_ROLE = keccak256("NODE_UPDATER_ROLE");

    /// @dev Node manager used to resolve pool prices.
    INodeManager private _nodeManager;

    /// @dev Node configuration per pool.
    mapping(IPool pool => OracleNode node) private _poolNodes;

    /// @notice Locks the implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with its role members and node manager.
    /// @dev Callable once per clone.
    /// @param  defaultAdmin      Account granted `DEFAULT_ADMIN_ROLE`, address(0) to leave unassigned
    /// @param  nodeUpdater       Account granted `NODE_UPDATER_ROLE`, address(0) to leave unassigned
    /// @param  nodeManager       Node manager used to resolve pool prices
    /// @param  poolNodes         Initial node configuration for each pool
    function initialize(
        address defaultAdmin,
        address nodeUpdater,
        address nodeManager,
        PoolNodeConfig[] calldata poolNodes
    ) external initializer {
        __AccessControlEnumerable_init();

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (nodeUpdater != address(0)) _grantRole(NODE_UPDATER_ROLE, nodeUpdater);
        _setNodeManager(nodeManager);

        for (uint256 i; i < poolNodes.length; ++i) {
            PoolNodeConfig calldata poolNode = poolNodes[i];
            _setNodeId(poolNode.pool, poolNode.nodeId, poolNode.assetDecimals);
        }
    }

    /// @inheritdoc INodeOracle
    function setNodeManager(address nodeManager) external override onlyRole(NODE_UPDATER_ROLE) {
        _setNodeManager(nodeManager);
    }

    /// @inheritdoc INodeOracle
    /// @dev Reverts if `nodeId` cannot be processed so a pool's node can be replaced but not removed.
    function setNodeId(address pool, bytes32 nodeId, uint8 assetDecimals)
        external
        override
        onlyRole(NODE_UPDATER_ROLE)
    {
        _setNodeId(pool, nodeId, assetDecimals);
    }

    /// @inheritdoc IOracle
    function getPrice(IPool pool) external view override returns (IOracle.PriceFeed memory) {
        OracleNode memory node = _poolNodes[pool];
        if (node.nodeId == bytes32(0)) revert NoNodeIdForPool(pool);
        NodeOutput.Data memory output = _nodeManager.process(node.nodeId);
        return IOracle.PriceFeed({price: output.price, assetDecimals: node.assetDecimals});
    }

    /// @inheritdoc INodeOracle
    function getNodeManager() external view override returns (INodeManager) {
        return _nodeManager;
    }

    /// @inheritdoc INodeOracle
    function getPoolNode(IPool pool) external view override returns (OracleNode memory) {
        return _poolNodes[pool];
    }

    /// @inheritdoc IVersioned
    function contractName() external pure override returns (string memory) {
        return "NodeOracle";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure override returns (string memory) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(AccessControlEnumerableUpgradeable, IERC165)
        returns (bool)
    {
        return interfaceId == type(IOracle).interfaceId || interfaceId == type(INodeOracle).interfaceId
            || interfaceId == type(IVersioned).interfaceId || super.supportsInterface(interfaceId);
    }

    /// @notice Sets a pool's node configuration after validating the node.
    /// @param  pool           Pool to configure
    /// @param  nodeId         Identifier of the node in the node manager
    /// @param  assetDecimals  Decimals of the pool's underlying asset
    function _setNodeId(address pool, bytes32 nodeId, uint8 assetDecimals) private {
        _nodeManager.process(nodeId);
        _poolNodes[IPool(pool)] = OracleNode({nodeId: nodeId, assetDecimals: assetDecimals});
        emit NodeIdSetForPool(IPool(pool), nodeId, assetDecimals);
    }

    /// @notice Sets the node manager, validating it supports the expected interface.
    /// @param  nodeManager  Node manager used to resolve pool prices
    function _setNodeManager(address nodeManager) private {
        if (!ERC165Checker.supportsInterface(nodeManager, type(INodeManager).interfaceId)) {
            revert InvalidNodeManager(nodeManager);
        }
        _nodeManager = INodeManager(nodeManager);
        emit NodeManagerSet(nodeManager);
    }
}
```

### src/pool/abstract/BasePool.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC3156FlashBorrower} from "@openzeppelin/contracts/interfaces/IERC3156FlashBorrower.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {Phase} from "../../hooks/interfaces/IHookReceiver.sol";
import {Hookable} from "../../hooks/abstract/Hookable.sol";
import {ActionLib} from "../../hooks/lib/ActionLib.sol";

import {IPool} from "../interfaces/IPool.sol";
import {FlashLendable} from "./FlashLendable.sol";

/// @title BasePool
/// @notice Base contract defining the pool operations which are routed through LendingCore.
/// @dev Provides the LendingCore-gated entry points and the hooks fired around them, and implements the whole of
///      `IPool` so every pool answers the same ABI whatever it can actually do. An operation a pool does not support
///      reverts `FunctionNotAvailable` from its internal function, and the total behind it reads zero. A pool gains an
///      operation by inheriting the contract that implements that capability. Every pool offers flash loans of its
///      asset, which are called directly rather than through LendingCore.
abstract contract BasePool is IPool, FlashLendable, Hookable {
    /// @notice LendingCore contract allowed to execute pool operations.
    address private _lendingCore;

    /// @notice Thrown when calling a LendingCore-only function from an account other than `lendingCore`.
    error NotLendingCoreCaller();

    /// @notice Reverts when a pool is asked to execute an operation it does not support.
    error FunctionNotAvailable();

    /// @notice Reverts when a token the pool denominates against reports different decimals than the pool expects.
    /// @param token Token reporting the mismatched decimals.
    /// @param decimals Decimals the token reports.
    /// @param expected Decimals the pool requires.
    error InvalidTokenDecimals(address token, uint8 decimals, uint8 expected);

    /// @notice Restricts a function to `lendingCore`.
    modifier onlyLendingCore() {
        if (msg.sender != _lendingCore) revert NotLendingCoreCaller();
        _;
    }

    /// @notice Initializes role members, the LendingCore dependency and flash loan status for an inheriting pool.
    /// @dev Must be called from the concrete pool's initializer, which is also responsible for initializing access
    ///      control and granting `DEFAULT_ADMIN_ROLE`.
    /// @param hookUpdater Initial hook updater role member.
    /// @param flashLoanConfigurator Initial flash loan config role member.
    /// @param initialHookReceiver Initial hook receiver, or the zero address to disable hooks.
    /// @param initialBeforeHookBitmap Initial before-hook bitmap.
    /// @param initialAfterHookBitmap Initial after-hook bitmap.
    /// @param lendingCore_ LendingCore address authorized to execute pool operations.
    /// @param initialFlashLoansEnabled Whether flash loans start enabled.
    function _initializePool(
        address hookUpdater,
        address flashLoanConfigurator,
        address initialHookReceiver,
        uint256 initialBeforeHookBitmap,
        uint256 initialAfterHookBitmap,
        address lendingCore_,
        bool initialFlashLoansEnabled
    ) internal onlyInitializing {
        _initializeHookable(hookUpdater, initialHookReceiver, initialBeforeHookBitmap, initialAfterHookBitmap);
        _initializeFlashLendable(flashLoanConfigurator, initialFlashLoansEnabled);
        _lendingCore = lendingCore_;//@audit no one can change it full trsut of deployer
    }

    /// @inheritdoc IPool
    /// @dev The BEFORE hook carries the request as asked for; the AFTER hook carries the amounts the pool resolved it
    ///      to, so a receiver acting on a share-denominated deposit sees the underlying it moved.
    function depositCollateral(address caller, uint256 assets, uint256 shares, address receiver)
        external
        override(IPool)
        onlyLendingCore
        returns (uint256 assetsDeposited, uint256 sharesMinted)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_DEPOSIT_COLLATERAL, abi.encode(receiver, caller, assets, shares));

        (assetsDeposited, sharesMinted) = _depositCollateral(caller, assets, shares, receiver);

        _fireHook(
            Phase.AFTER, ActionLib.POOL_DEPOSIT_COLLATERAL, abi.encode(receiver, caller, assetsDeposited, sharesMinted)
        );
    }

    /// @inheritdoc IPool
    /// @dev The BEFORE hook carries the request as asked for; the AFTER hook carries the amounts the pool resolved it
    ///      to, so a receiver acting on a share-denominated withdrawal sees the underlying it moved.
    function withdrawCollateral(address caller, uint256 assets, uint256 shares, address receiver)
        external
        override(IPool)
        onlyLendingCore
        returns (uint256 assetsWithdrawn, uint256 sharesBurned)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_WITHDRAW_COLLATERAL, abi.encode(caller, receiver, assets, shares));

        (assetsWithdrawn, sharesBurned) = _withdrawCollateral(caller, assets, shares, receiver);

        _fireHook(
            Phase.AFTER, ActionLib.POOL_WITHDRAW_COLLATERAL, abi.encode(caller, receiver, assetsWithdrawn, sharesBurned)
        );
    }

    /// @inheritdoc IPool
    /// @dev The AFTER hook carries the shares the seizure moved alongside the underlying it was priced at, since what
    ///      `receiver` is paid in depends on the pool.
    function seizeCollateral(address violator, uint256 assets, address receiver)
        external
        override(IPool)
        onlyLendingCore
        returns (uint256 assetsSeized, uint256 sharesSeized)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_SEIZE_COLLATERAL, abi.encode(violator, receiver, assets));

        (assetsSeized, sharesSeized) = _seizeCollateral(violator, assets, receiver);

        _fireHook(
            Phase.AFTER, ActionLib.POOL_SEIZE_COLLATERAL, abi.encode(violator, receiver, assetsSeized, sharesSeized)
        );
    }

    /// @inheritdoc IPool
    function borrow(address caller, uint256 amount, address receiver) external override(IPool) onlyLendingCore {
        _fireHook(Phase.BEFORE, ActionLib.POOL_BORROW, abi.encode(caller, receiver, amount));

        _borrow(caller, amount, receiver);

        _fireHook(Phase.AFTER, ActionLib.POOL_BORROW, abi.encode(caller, receiver, amount));
    }

    /// @inheritdoc IPool
    function repay(address caller, uint256 amount, address receiver)
        external
        override(IPool)
        onlyLendingCore
        returns (uint256 repayment)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_REPAY, abi.encode(receiver, caller, amount));

        repayment = _repay(caller, amount, receiver);

        _fireHook(Phase.AFTER, ActionLib.POOL_REPAY, abi.encode(receiver, caller, repayment));
    }

    /// @inheritdoc IPool
    function writeOffDebt(address account) external override(IPool) onlyLendingCore returns (uint256 writtenOff) {
        _fireHook(Phase.BEFORE, ActionLib.POOL_WRITE_OFF_DEBT, abi.encode(account));

        writtenOff = _writeOffDebt(account);

        _fireHook(Phase.AFTER, ActionLib.POOL_WRITE_OFF_DEBT, abi.encode(account, writtenOff));
    }

    /// @inheritdoc FlashLendable
    /// @dev Lends the pool's asset without touching its accounting, so the receiver may put the loan through any pool
    ///      operation within the callback, such as depositing it as collateral. The pool's balance falls short of what
    ///      it has accounted for until the loan is repaid, so an operation within the callback that pays underlying out
    ///      can fail on the transfer rather than on the pool's own checks. Fires `POOL_FLASH_LOAN` hooks around it.
    function flashLoan(IERC3156FlashBorrower receiver, address token, uint256 amount, bytes calldata data)
        public
        override(FlashLendable)
        returns (bool success)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_FLASH_LOAN, abi.encode(msg.sender, address(receiver), amount));

        success = super.flashLoan(receiver, token, amount, data);

        _fireHook(Phase.AFTER, ActionLib.POOL_FLASH_LOAN, abi.encode(msg.sender, address(receiver), amount));
    }

    /// @inheritdoc IPool
    function lendingCore() public view override(IPool) returns (address) {
        return _lendingCore;
    }

    /// @inheritdoc IPool
    function asset() public view virtual override(IPool) returns (address);

    /// @inheritdoc IPool
    function totalAssets() public view virtual override(IPool) returns (uint256);

    /// @inheritdoc IPool
    /// @dev Zero unless the pool supports collateral.
    function totalCollateral() public view virtual override(IPool) returns (uint256) {
        return 0;
    }

    /// @inheritdoc IPool
    /// @dev Zero unless the pool supports borrowing.
    function totalDebt() public view virtual override(IPool) returns (uint256) {
        return 0;
    }

    /// @inheritdoc IPool
    /// @dev Zero unless the pool supports collateral.
    function collateralOf(address) public view virtual override(IPool) returns (uint256) {
        return 0;
    }

    /// @inheritdoc IPool
    /// @dev Zero unless the pool supports borrowing.
    function debtOf(address) public view virtual override(IPool) returns (uint256) {
        return 0;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(IERC165, AccessControlEnumerableUpgradeable, FlashLendable)
        returns (bool)
    {
        return interfaceId == type(IPool).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    /// @notice Applies collateral deposit accounting.
    /// @dev Reverts unless the pool supports collateral. Returns the request with the derived amount filled in.
    function _depositCollateral(address, uint256, uint256, address) internal virtual returns (uint256, uint256) {
        revert FunctionNotAvailable();
    }

    /// @notice Applies collateral withdrawal accounting.
    /// @dev Reverts unless the pool supports collateral. Returns the request with the derived amount filled in.
    function _withdrawCollateral(address, uint256, uint256, address) internal virtual returns (uint256, uint256) {
        revert FunctionNotAvailable();
    }

    /// @notice Applies collateral seizure accounting.
    /// @dev Reverts unless the pool supports collateral. Returns the underlying seized and the shares it moved.
    function _seizeCollateral(address, uint256, address) internal virtual returns (uint256, uint256) {
        revert FunctionNotAvailable();
    }

    /// @notice Applies debt accounting and transfers borrowed underlying to a receiver.
    /// @dev Reverts unless the pool supports borrowing.
    function _borrow(address, uint256, address) internal virtual {
        revert FunctionNotAvailable();
    }

    /// @notice Applies repayment accounting for an account's debt.
    /// @dev Reverts unless the pool supports borrowing.
    function _repay(address, uint256, address) internal virtual returns (uint256) {
        revert FunctionNotAvailable();
    }

    /// @notice Applies write-off accounting for an account's debt.
    /// @dev Reverts unless the pool supports borrowing.
    function _writeOffDebt(address) internal virtual returns (uint256) {
        revert FunctionNotAvailable();
    }

    /// @inheritdoc FlashLendable
    /// @dev The pool's asset.
    function _flashLoanToken() internal view override(FlashLendable) returns (address) {
        return asset();
    }

    /// @notice Validates that a token the pool denominates against reports the decimals the pool expects.
    /// @dev Deployment wires each token its own decimals, so a pool asserts the parity its accounting assumes rather
    ///      than trusting it.
    /// @param token Token to validate.
    /// @param expected Decimals the pool requires the token to report.
    function _validateTokenDecimals(address token, uint8 expected) internal view {
        uint8 actual = IERC20Metadata(token).decimals();
        if (actual != expected) revert InvalidTokenDecimals(token, actual, expected);
    }
}
```

### src/pool/abstract/Borrowable.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {Phase} from "../../hooks/interfaces/IHookReceiver.sol";
import {ActionLib} from "../../hooks/lib/ActionLib.sol";

import {IDebtToken} from "../debt/interfaces/IDebtToken.sol";
import {IBorrowable} from "../interfaces/IBorrowable.sol";
import {IOnlendFeeRegistry} from "../interfaces/IOnlendFeeRegistry.sol";
import {InterestMath} from "../lib/InterestMath.sol";
import {ShareMath} from "../lib/ShareMath.sol";
import {BasePool} from "./BasePool.sol";

/// @title  Borrowable
/// @notice Gives a pool an ERC-4626 supply side whose deposited assets can be borrowed through LendingCore. See
///         {IBorrowable}.
/// @dev    Total assets cover idle liquidity and outstanding debt. Idle liquidity is accounted as assets move rather
///         than read from the pool's balance, so underlying transferred in outside a pool operation raises neither the
///         share price nor the liquidity borrowers can draw on. The pool's balance may therefore exceed what it has
///         accounted for.
///
///         Fee-on-transfer assets are not supported. A transfer that delivers less than it was asked for is still
///         booked in full, so the pool would account for underlying it never received.
///
///         Rebasing assets are not supported. A balance restated in place moves without any transfer to account for, so
///         the pool would account for underlying it no longer holds.
///
///         Accrued interest is split between depositors, the operator and Onlend. The debt token reports the interest
///         and the part of it retained under the retention rate, and the pool splits that into the operator's fee and
///         Onlend's fee using the configuration read from the fee registry. Both fees are held as pool shares, so they
///         earn the deposit rate and bear loss alongside depositors. Operator and Onlend fee shares count towards
///         `totalSupply` from the moment they accrue but are only minted as ERC-20 balances when claimed, so
///         `totalSupply` exceeds the sum of all `balanceOf` by `totalOperatorFeeShares` plus `totalOnlendFeeShares`.
///
///         Debt accounting and interest-rate-model assignment are delegated to the deployed debt token.
abstract contract Borrowable is IBorrowable, BasePool, ERC4626Upgradeable {
    /// @notice Role allowed to set the account the operator's fee shares are minted to.
    bytes32 public constant OPERATOR_FEE_CONFIG_ROLE = keccak256("OPERATOR_FEE_CONFIG_ROLE");

    /// @notice Debt token responsible for debt, borrow-index and interest-rate accounting.
    IDebtToken private _debtToken;
    /// @notice Registry the Onlend fee configuration and fee recipient are read from.
    /// @dev Trusted: its fee configuration and recipient are used without bounds checks.
    IOnlendFeeRegistry private _feeRegistry;
    /// @notice Account the operator's fee shares are minted to.
    address private _operatorFeeRecipient;
    /// @notice Onlend fixed fee in force since the last rate update, in bps.
    uint16 private _fixedFeeBps;
    /// @notice Onlend split fee in force since the last rate update, in bps.
    uint16 private _splitFeeBps;
    /// @notice Underlying held by the pool and not lent to borrowers, as the pool has accounted for it.
    uint256 internal _idleLiquidity;
    /// @notice Pool shares accrued from the operator's fee and not yet minted as ERC-20 balances.
    uint256 internal _storedOperatorFeeShares;
    /// @notice Pool shares accrued from Onlend's fee and not yet minted as ERC-20 balances.
    uint256 internal _storedOnlendFeeShares;

    /// @notice Emitted when operator and Onlend fee shares are claimed.
    /// @param  caller               Account that claimed.
    /// @param  operatorFeeRecipient Account the operator fee shares were minted to.
    /// @param  onlendFeeRecipient   Account the Onlend fee shares were minted to.
    /// @param  operatorFeeShares    Operator fee shares claimed.
    /// @param  onlendFeeShares      Onlend fee shares claimed.
    event FeeSharesClaimed(
        address indexed caller,
        address indexed operatorFeeRecipient,
        address indexed onlendFeeRecipient,
        uint256 operatorFeeShares,
        uint256 onlendFeeShares
    );
    /// @notice Emitted when the operator fee recipient is set.
    /// @param  operatorFeeRecipient New operator fee recipient.
    event OperatorFeeRecipientSet(address indexed operatorFeeRecipient);
    /// @notice Emitted when an account's debt is written off without repayment.
    /// @param  account Account whose debt was written off.
    /// @param  amount  Underlying amount of debt written off.
    event DebtWrittenOff(address indexed account, uint256 amount);
    /// @notice Emitted when interest is accrued and the operator's and Onlend's fees on it are booked as fee shares.
    /// @param  interest          Interest accrued since the last accrual, in underlying assets.
    /// @param  operatorFee       Operator's fee on the interest, in underlying assets.
    /// @param  onlendFee         Onlend's fee on the interest, in underlying assets.
    /// @param  operatorFeeShares Operator fee shares `operatorFee` bought.
    /// @param  onlendFeeShares   Onlend fee shares `onlendFee` bought.
    event InterestAccrued(
        uint256 interest, uint256 operatorFee, uint256 onlendFee, uint256 operatorFeeShares, uint256 onlendFeeShares
    );
    /// @notice Emitted when the pool picks up a changed Onlend fee configuration from the fee registry.
    /// @dev    The registry is read on every rate update; this is emitted only when what it returns has changed.
    /// @param  fixedFeeBps Share of all accrued interest taken by Onlend on top of the retention, in bps.
    /// @param  splitFeeBps Share of the retained interest taken by Onlend, in bps.
    event OnlendFeeConfigUpdated(uint16 fixedFeeBps, uint16 splitFeeBps);
    /// @notice Emitted each time the pool recomputes its interest rates, with its state at that point.
    /// @dev    Every operation that changes any of the three ends by recomputing rates, so the latest event gives the
    ///         pool's state as of the last operation.
    /// @param  idleLiquidity Underlying held by the pool and not lent to borrowers, as the pool has accounted for it.
    /// @param  totalDebt     Outstanding debt, including interest accrued to the current block.
    /// @param  totalSupply   Pool shares, including operator and Onlend fee shares not yet claimed.
    event PoolStateUpdated(uint256 idleLiquidity, uint256 totalDebt, uint256 totalSupply);

    /// @notice Reverts when a debt token does not support `IDebtToken`.
    /// @param  debtToken Invalid debt token address.
    error InvalidDebtToken(address debtToken);
    /// @notice Reverts when a fee registry does not support `IOnlendFeeRegistry`.
    /// @param  feeRegistry Invalid fee registry address.
    error InvalidFeeRegistry(address feeRegistry);
    /// @notice Reverts when an operation requests or resolves to zero assets or zero shares.
    error ZeroAmount();
    /// @notice Reverts when the operator fee recipient is the zero address.
    error InvalidOperatorFeeRecipient();
    /// @notice Reverts when borrowing more underlying than the pool holds idle.
    /// @param  amount    Requested borrow amount.
    /// @param  available Idle liquidity available to borrow.
    error InsufficientIdleLiquidity(uint256 amount, uint256 available);
    /// @notice Reverts when attempting to repay an account with no outstanding debt.
    /// @param  account Account with no debt.
    error NoDebt(address account);

    /// @notice Initializes the ERC-4626 vault, debt token and fee registry dependencies for an inheriting pool.
    /// @dev Must be called from the concrete pool's initializer. Grants only `OPERATOR_FEE_CONFIG_ROLE`.
    /// @param  operatorFeeConfigurator Initial operator fee config role member.
    /// @param  asset_                  Underlying asset managed by the ERC-4626 vault.
    /// @param  name_                   Pool share token name.
    /// @param  symbol_                 Pool share token symbol.
    /// @param  debtToken_              Debt token associated with this pool.
    /// @param  feeRegistry_            Registry the Onlend fee configuration and fee recipient are read from.
    /// @param  operatorFeeRecipient_   Initial account the operator's fee shares are minted to.
    function _initializeBorrowable(
        address operatorFeeConfigurator,
        IERC20Metadata asset_,
        string calldata name_,
        string calldata symbol_,
        address debtToken_,
        address feeRegistry_,
        address operatorFeeRecipient_
    ) internal onlyInitializing {
        _validateDebtToken(debtToken_);
        _validateTokenDecimals(debtToken_, asset_.decimals());
        _validateFeeRegistry(feeRegistry_);

        __ERC20_init(name_, symbol_);
        __ERC4626_init(asset_);

        _debtToken = IDebtToken(debtToken_);
        _feeRegistry = IOnlendFeeRegistry(feeRegistry_);
        _setOperatorFeeRecipient(operatorFeeRecipient_);
        _updateOnlendFeeConfig();

        if (operatorFeeConfigurator != address(0)) _grantRole(OPERATOR_FEE_CONFIG_ROLE, operatorFeeConfigurator);
    }

    /// @inheritdoc IBorrowable
    /// @dev Accrues interest and then recomputes borrow, retention and deposit interest rates and refreshes the Onlend
    ///      fee configuration. IRM borrow and retention rates, and the Onlend fee configuration, may change without any
    ///      pool accounting operation. Interest is accrued first so the previous rates and fees apply to the elapsed
    ///      period and the new ones apply from the current timestamp onward.
    function syncInterestRate() external {
        _accrueInterest();
        _updateInterestRates();
    }

    /// @inheritdoc IBorrowable
    /// @dev Fires `POOL_SYNC_ACCOUNT` hooks before and after synchronization. Interest is accrued before the account is
    ///      synchronized and rates are recomputed.
    function syncAccount(address account) external {
        _fireHook(Phase.BEFORE, ActionLib.POOL_SYNC_ACCOUNT, abi.encode(account));

        _accrueInterest();

        _debtToken.syncAccount(account);

        _updateInterestRates();

        _fireHook(Phase.AFTER, ActionLib.POOL_SYNC_ACCOUNT, abi.encode(account));
    }

    /// @notice Mints all accrued operator and Onlend fee shares to their recipients as ERC-20 pool shares.
    /// @dev Callable by anyone: each bucket can only go to its configured recipient, the pool's operator fee recipient
    ///      and the fee registry's recipient, so the caller decides only when they are claimed. Both buckets are always
    ///      claimed together, so a hook that blocks the claim blocks the operator's fee along with Onlend's. Interest
    ///      is accrued first so shares accrued up to the current timestamp are claimed. `totalSupply` is unchanged by
    ///      the claim: the shares already counted towards it, so claiming dilutes nobody. The recipients redeem them
    ///      like any other share holder, subject to idle liquidity. Fires `POOL_CLAIM_FEE_SHARES` hooks around the
    ///      claim: fee shares are held by no account until they are claimed, so this is the point at which they enter a
    ///      balance.
    /// @return operatorFeeShares Operator fee shares claimed.
    /// @return onlendFeeShares   Onlend fee shares claimed.
    function claimFeeShares() external returns (uint256 operatorFeeShares, uint256 onlendFeeShares) {
        address operatorFeeRecipient_ = _operatorFeeRecipient;
        address onlendFeeRecipient = _feeRegistry.feeRecipient();

        _fireHook(
            Phase.BEFORE,
            ActionLib.POOL_CLAIM_FEE_SHARES,
            abi.encode(msg.sender, operatorFeeRecipient_, onlendFeeRecipient)
        );

        _accrueInterest();

        operatorFeeShares = _storedOperatorFeeShares;
        onlendFeeShares = _storedOnlendFeeShares;
        if (operatorFeeShares == 0 && onlendFeeShares == 0) revert ZeroAmount();

        _storedOperatorFeeShares = 0;
        _storedOnlendFeeShares = 0;
        if (operatorFeeShares > 0) ERC20Upgradeable._mint(operatorFeeRecipient_, operatorFeeShares);
        if (onlendFeeShares > 0) ERC20Upgradeable._mint(onlendFeeRecipient, onlendFeeShares);

        emit FeeSharesClaimed(msg.sender, operatorFeeRecipient_, onlendFeeRecipient, operatorFeeShares, onlendFeeShares);

        _fireHook(
            Phase.AFTER,
            ActionLib.POOL_CLAIM_FEE_SHARES,
            abi.encode(msg.sender, operatorFeeRecipient_, onlendFeeRecipient, operatorFeeShares, onlendFeeShares)
        );
    }

    /// @notice Sets the account the operator's fee shares are minted to.
    /// @dev Applies to every claim made from now on, including shares already accrued but not yet claimed.
    /// @param  operatorFeeRecipient_ New operator fee recipient.
    function setOperatorFeeRecipient(address operatorFeeRecipient_) external onlyRole(OPERATOR_FEE_CONFIG_ROLE) {
        _setOperatorFeeRecipient(operatorFeeRecipient_);
    }

    /// @inheritdoc IBorrowable
    function debtToken() external view returns (address) {
        return address(_debtToken);
    }

    /// @notice Returns the registry the Onlend fee configuration and fee recipient are read from.
    /// @return Fee registry address.
    function feeRegistry() external view returns (address) {
        return address(_feeRegistry);
    }

    /// @notice Returns the account the operator's fee shares are minted to.
    /// @return Operator fee recipient address.
    function operatorFeeRecipient() external view returns (address) {
        return _operatorFeeRecipient;
    }

    /// @notice Returns the Onlend fee configuration in force since the last rate update.
    /// @dev Read from the fee registry alongside the borrow and retention rates, so a change made in the registry
    ///      applies from the pool's next rate update onward and never to interest already accruing.
    /// @return fixedFeeBps Share of all accrued interest taken by Onlend on top of the retention, in bps.
    /// @return splitFeeBps Share of the retained interest taken by Onlend, in bps.
    function onlendFeeConfig() external view returns (uint16 fixedFeeBps, uint16 splitFeeBps) {
        return (_fixedFeeBps, _splitFeeBps);
    }

    /// @inheritdoc IBorrowable
    /// @dev Accounted as assets move rather than read from the pool's balance, so underlying donated to the pool is not
    ///      counted and the pool's balance may exceed it. Flash loans do not move it, so during a flash loan's callback
    ///      it may exceed the pool's balance instead. Caps what a borrow can draw and what a redemption can pay out.
    function idleLiquidity() external view returns (uint256) {
        return _idleLiquidity;
    }

    /// @notice Returns the pool shares accrued from the operator's fee and not yet claimed.
    /// @dev Counted by `totalSupply` but held by no account, so these shares are backed by pool assets while unminted.
    ///      Includes the operator fee shares on interest accrued since the last pool operation.
    /// @return Unclaimed operator fee shares.
    function totalOperatorFeeShares() external view returns (uint256) {
        (uint256 pendingOperatorFeeShares,) = _pendingFeeShares();
        return _storedOperatorFeeShares + pendingOperatorFeeShares;
    }

    /// @notice Returns the pool shares accrued from Onlend's fee and not yet claimed.
    /// @dev Counted by `totalSupply` but held by no account, so these shares are backed by pool assets while unminted.
    ///      Includes the Onlend fee shares on interest accrued since the last pool operation.
    /// @return Unclaimed Onlend fee shares.
    function totalOnlendFeeShares() external view returns (uint256) {
        (, uint256 pendingOnlendFeeShares) = _pendingFeeShares();
        return _storedOnlendFeeShares + pendingOnlendFeeShares;
    }

    /// @inheritdoc IBorrowable
    /// @dev Derived on read rather than stored, so the debt and assets it prices against are current as of this block.
    ///      The rates behind the yield are still the stored ones, so a debt token whose rate moves with external state
    ///      is not reflected until the next pool operation recomputes them. The same holds for the Onlend fee
    ///      configuration. The virtual shares take the same cut of an incoming yield as they do of the assets backing
    ///      it.
    function depositInterestRate() external view returns (uint256) {
        (uint256 interest, uint256 retained) = _debtToken.annualInterest();
        (uint256 operatorFee, uint256 onlendFee) = InterestMath.calcFees(interest, retained, _fixedFeeBps, _splitFeeBps);

        return InterestMath.calcDepositInterestRate(
            interest - operatorFee - onlendFee, totalAssets() + ShareMath.VIRTUAL_ASSETS
        );
    }

    /// @inheritdoc IERC4626
    /// @dev Accrues interest before calculating shares, recomputes rates after depositing, and fires `POOL_DEPOSIT`
    ///      hooks around the operation.
    function deposit(uint256 assets, address receiver) public override(ERC4626Upgradeable) returns (uint256 shares) {
        _fireHook(Phase.BEFORE, ActionLib.POOL_DEPOSIT, abi.encode(receiver, msg.sender, msg.sender, assets));

        _accrueInterest();

        shares = super.deposit(assets, receiver);

        _updateInterestRates();

        _fireHook(Phase.AFTER, ActionLib.POOL_DEPOSIT, abi.encode(receiver, msg.sender, msg.sender, assets, shares));
    }

    /// @inheritdoc IERC4626
    /// @dev Accrues interest before calculating assets, recomputes rates after minting, and fires `POOL_MINT` hooks
    ///      around the operation.
    function mint(uint256 shares, address receiver) public override(ERC4626Upgradeable) returns (uint256 assets) {
        _fireHook(Phase.BEFORE, ActionLib.POOL_MINT, abi.encode(receiver, msg.sender, msg.sender, shares));

        _accrueInterest();

        assets = super.mint(shares, receiver);

        _updateInterestRates();

        _fireHook(Phase.AFTER, ActionLib.POOL_MINT, abi.encode(receiver, msg.sender, msg.sender, assets, shares));
    }

    /// @inheritdoc IERC4626
    /// @dev Accrues interest before calculating shares, recomputes rates after withdrawing, and fires `POOL_WITHDRAW`
    ///      hooks around the operation. Available assets are limited by idle liquidity.
    function withdraw(uint256 assets, address receiver, address owner)
        public
        override(ERC4626Upgradeable)
        returns (uint256 shares)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_WITHDRAW, abi.encode(owner, receiver, msg.sender, assets));

        _accrueInterest();

        shares = super.withdraw(assets, receiver, owner);

        _updateInterestRates();

        _fireHook(Phase.AFTER, ActionLib.POOL_WITHDRAW, abi.encode(owner, receiver, msg.sender, assets, shares));
    }

    /// @inheritdoc IERC4626
    /// @dev Accrues interest before calculating assets, recomputes rates after redeeming, and fires `POOL_REDEEM` hooks
    ///      around the operation. Redeemable shares are limited by idle liquidity.
    function redeem(uint256 shares, address receiver, address owner)
        public
        override(ERC4626Upgradeable)
        returns (uint256 assets)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_REDEEM, abi.encode(owner, receiver, msg.sender, shares));

        _accrueInterest();

        assets = super.redeem(shares, receiver, owner);

        _updateInterestRates();

        _fireHook(Phase.AFTER, ActionLib.POOL_REDEEM, abi.encode(owner, receiver, msg.sender, assets, shares));
    }

    /// @inheritdoc IERC20
    /// @dev Fires `POOL_TRANSFER` hooks before and after transferring pool shares.
    function transfer(address to, uint256 amount) public override(ERC20Upgradeable, IERC20) returns (bool) {
        _fireHook(Phase.BEFORE, ActionLib.POOL_TRANSFER, abi.encode(msg.sender, to, msg.sender, amount));

        bool ok = super.transfer(to, amount);

        _fireHook(Phase.AFTER, ActionLib.POOL_TRANSFER, abi.encode(msg.sender, to, msg.sender, amount));

        return ok;
    }

    /// @inheritdoc IERC20
    /// @dev Fires `POOL_TRANSFER` hooks before and after transferring pool shares using an allowance.
    function transferFrom(address from, address to, uint256 amount)
        public
        override(ERC20Upgradeable, IERC20)
        returns (bool)
    {
        _fireHook(Phase.BEFORE, ActionLib.POOL_TRANSFER, abi.encode(from, to, msg.sender, amount));

        bool ok = super.transferFrom(from, to, amount);

        _fireHook(Phase.AFTER, ActionLib.POOL_TRANSFER, abi.encode(from, to, msg.sender, amount));

        return ok;
    }

    /// @inheritdoc IERC4626
    function asset() public view virtual override(BasePool, ERC4626Upgradeable) returns (address) {
        return ERC4626Upgradeable.asset();
    }

    /// @inheritdoc IERC4626
    /// @dev Includes idle liquidity and outstanding debt. The operator's and Onlend's fees are not deducted; they are
    ///      claimed by the operator and Onlend fee shares counted in `totalSupply`.
    function totalAssets() public view virtual override(BasePool, ERC4626Upgradeable) returns (uint256) {
        return _idleLiquidity + totalDebt();
    }

    /// @inheritdoc BasePool
    function totalDebt() public view virtual override(BasePool) returns (uint256) {
        return _debtToken.totalSupply();
    }

    /// @inheritdoc BasePool
    function debtOf(address account) public view virtual override(BasePool) returns (uint256) {
        return _debtToken.balanceOf(account);
    }

    /// @inheritdoc IERC20
    /// @dev Includes operator and Onlend fee shares, which have accrued but are not yet held by any account. Also
    ///      includes the operator and Onlend fee shares on interest accrued since the last pool operation.
    function totalSupply() public view override(ERC20Upgradeable, IERC20) returns (uint256) {
        (uint256 pendingOperatorFeeShares, uint256 pendingOnlendFeeShares) = _pendingFeeShares();
        return _storedSupply() + pendingOperatorFeeShares + pendingOnlendFeeShares;
    }

    /// @inheritdoc IERC4626
    /// @dev Limits deposits to the assets whose shares, rounded down, keep total supply within
    ///      `ShareMath.MAX_DEPOSIT_SHARES`.
    function maxDeposit(address receiver) public view override(ERC4626Upgradeable) returns (uint256) {
        return convertToAssets(maxMint(receiver));
    }

    /// @inheritdoc IERC4626
    /// @dev Limits minted shares to those that keep total supply within `ShareMath.MAX_DEPOSIT_SHARES`. Shares issued
    ///      on interest can take total supply past it, leaving nothing to mint.
    function maxMint(address) public view override(ERC4626Upgradeable) returns (uint256) {
        return Math.saturatingSub(ShareMath.MAX_DEPOSIT_SHARES, totalSupply());
    }

    /// @inheritdoc IERC4626
    /// @dev Conservatively limits redeemable shares by the underlying currently held by the pool. Overriding this alone
    ///      is sufficient: `maxWithdraw` is defined as `previewRedeem(maxRedeem(owner))` and so inherits the same cap.
    function maxRedeem(address owner) public view override(ERC4626Upgradeable) returns (uint256) {
        return Math.min(ERC4626Upgradeable.maxRedeem(owner), convertToShares(_idleLiquidity));
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view virtual override returns (bool) {
        return interfaceId == type(IBorrowable).interfaceId || super.supportsInterface(interfaceId);
    }

    /// @notice Applies debt accounting and transfers borrowed underlying to a receiver.
    /// @dev Interest is accrued before debt is minted. Only the liquidity the pool has accounted for can be lent out,
    ///      so underlying donated to the pool is not borrowable.
    /// @param  caller   Account whose debt is increased.
    /// @param  amount   Amount of underlying borrowed.
    /// @param  receiver Account receiving the borrowed underlying.
    function _borrow(address caller, uint256 amount, address receiver) internal virtual override(BasePool) {
        if (amount == 0) revert ZeroAmount();
        if (amount > _idleLiquidity) revert InsufficientIdleLiquidity(amount, _idleLiquidity);

        _accrueInterest();

        _debtToken.mint(caller, amount);

        _transferOut(receiver, amount);

        _updateInterestRates();
    }

    /// @notice Applies repayment accounting for an account's debt.
    /// @dev Interest is accrued before reading `receiver`'s debt. The amount transferred and burned is capped to the
    ///      outstanding debt.
    /// @param  caller   Account providing the repayment funds.
    /// @param  amount   Requested repayment amount.
    /// @param  receiver Account whose debt is reduced.
    /// @return repayment Actual underlying amount transferred and applied to the debt.
    function _repay(address caller, uint256 amount, address receiver)
        internal
        virtual
        override(BasePool)
        returns (uint256 repayment)
    {
        if (amount == 0) revert ZeroAmount();

        _accrueInterest();

        uint256 debt = _debtToken.balanceOf(receiver);
        if (debt == 0) revert NoDebt(receiver);

        repayment = Math.min(amount, debt);

        // LendingCore binds `caller` to the account providing the repayment funds.
        // slither-disable-next-line arbitrary-send-erc20
        _transferIn(caller, repayment);
        _debtToken.burn(receiver, repayment);

        _updateInterestRates();
    }

    /// @notice Applies write-off accounting for an account's debt.
    /// @dev Burns the debt as `_repay` does but with no underlying transferred in, so total assets fall by the amount
    ///      written off while total supply is unchanged. Interest is accrued first, so retention up to now is booked
    ///      against the debt it accrued on before that debt is removed.
    ///
    ///      Writing off nearly all of the pool's assets drives the share price close to zero, and new deposits buy
    ///      shares at that same price rather than restoring it, so each such write-off multiplies the supply by up to
    ///      the ratio of shares to the assets left. Deposits stop at `ShareMath.MAX_DEPOSIT_SHARES` and fee shares at
    ///      `ShareMath.MAX_TOTAL_SHARES`, so a pool wiped out again and again stops taking deposits rather than
    ///      overflowing.
    /// @param  account Account whose debt is written off.
    /// @return writtenOff Underlying amount of debt written off.
    function _writeOffDebt(address account) internal virtual override(BasePool) returns (uint256 writtenOff) {
        _accrueInterest();

        writtenOff = _debtToken.balanceOf(account);
        if (writtenOff == 0) revert NoDebt(account);

        _debtToken.burn(account, writtenOff);

        emit DebtWrittenOff(account, writtenOff);

        _updateInterestRates();
    }

    /// @notice Accrues interest and converts the operator's and Onlend's fees on it into operator and Onlend fee
    ///         shares.
    /// @dev Sole caller of `IDebtToken.accrueInterest`, whose return value is destroyed if it is not booked here. Must
    ///      run before any conversion between assets and shares, so those price against the accrued state.
    ///
    ///      Debt is borrowed out of the pool's assets, which deposits bring to at most about
    ///      `ShareMath.MAX_DEPOSIT_SHARES` times the share price, and the price rises no faster than interest
    ///      compounds. Debt therefore overflows only once interest has compounded about 2^128-fold since deployment,
    ///      which takes at least about 9 years at a 1,000% rate. Once it does, accrual reverts and blocks the
    ///      repayment, liquidation and write-off that would clear the debt. This is an accepted risk.
    function _accrueInterest() internal {
        (uint256 accrued, uint256 retained) = _debtToken.accrueInterest();
        if (accrued == 0) return;

        (uint256 operatorFee, uint256 onlendFee, uint256 operatorFeeShares, uint256 onlendFeeShares) =
            _feeShares(accrued, retained);
        _storedOperatorFeeShares += operatorFeeShares;
        _storedOnlendFeeShares += onlendFeeShares;

        emit InterestAccrued(accrued, operatorFee, onlendFee, operatorFeeShares, onlendFeeShares);
    }

    /// @inheritdoc ERC4626Upgradeable
    /// @dev Ensures users aren't depositing assets for zero shares.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares)
        internal
        override(ERC4626Upgradeable)
    {
        if (assets == 0 || shares == 0) revert ZeroAmount();

        super._deposit(caller, receiver, assets, shares);
    }

    /// @inheritdoc ERC4626Upgradeable
    /// @dev Ensures users' aren't withdrawing shares for zero assets.
    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override(ERC4626Upgradeable)
    {
        if (assets == 0 || shares == 0) revert ZeroAmount();

        super._withdraw(caller, receiver, owner, assets, shares);
    }

    /// @inheritdoc ERC4626Upgradeable
    /// @dev Books the underlying into idle liquidity once it has arrived, so a reentrant caller never sees liquidity
    ///      the pool has not received.
    function _transferIn(address from, uint256 assets) internal override(ERC4626Upgradeable) {
        super._transferIn(from, assets);

        _idleLiquidity += assets;
    }

    /// @inheritdoc ERC4626Upgradeable
    /// @dev Books the underlying out of idle liquidity before it leaves, so a reentrant caller never sees liquidity the
    ///      pool has already committed.
    function _transferOut(address to, uint256 assets) internal override(ERC4626Upgradeable) {
        _idleLiquidity -= assets;

        super._transferOut(to, assets);
    }

    /// @notice Recomputes the debt token's borrow and retention rates against current idle liquidity, and refreshes the
    ///         Onlend fee configuration from the fee registry.
    /// @dev Interest must already be accrued to the current block. Borrow rates price against real idle liquidity
    ///      alone, which is what a borrower can actually draw on. The fee configuration is refreshed alongside the
    ///      rates so that, like them, a change made in the registry applies from the current timestamp onward and never
    ///      to interest already accruing. Emits `PoolStateUpdated` with the resulting pool state, reading the stored
    ///      supply since, with interest accrued, no fee shares are pending.
    function _updateInterestRates() internal {
        _debtToken.updateBorrowRates(_idleLiquidity);
        _updateOnlendFeeConfig();

        emit PoolStateUpdated(_idleLiquidity, totalDebt(), _storedSupply());
    }

    /// @notice Sets the account the operator's fee shares are minted to.
    /// @dev Rejects the zero address, to which minting reverts, so a misconfigured recipient cannot leave every claim
    ///      reverting until it is replaced.
    /// @param  operatorFeeRecipient_ New operator fee recipient.
    function _setOperatorFeeRecipient(address operatorFeeRecipient_) internal {
        if (operatorFeeRecipient_ == address(0)) revert InvalidOperatorFeeRecipient();

        _operatorFeeRecipient = operatorFeeRecipient_;

        emit OperatorFeeRecipientSet(operatorFeeRecipient_);
    }

    /// @inheritdoc ERC4626Upgradeable
    /// @dev Prices against `ShareMath`'s virtual amounts rather than the inherited single unit.
    function _convertToShares(uint256 assets, Math.Rounding rounding)
        internal
        view
        override(ERC4626Upgradeable)
        returns (uint256)
    {
        return ShareMath.toShares(assets, totalSupply(), totalAssets(), rounding);
    }

    /// @inheritdoc ERC4626Upgradeable
    /// @dev Prices against `ShareMath`'s virtual amounts rather than the inherited single unit.
    function _convertToAssets(uint256 shares, Math.Rounding rounding)
        internal
        view
        override(ERC4626Upgradeable)
        returns (uint256)
    {
        return ShareMath.toAssets(shares, totalSupply(), totalAssets(), rounding);
    }

    /// @notice Validates a debt token dependency.
    /// @param  debtToken_ Debt token dependency to validate.
    function _validateDebtToken(address debtToken_) internal view {
        if (!ERC165Checker.supportsInterface(debtToken_, type(IDebtToken).interfaceId)) {
            revert InvalidDebtToken(debtToken_);
        }
    }

    /// @notice Validates a fee registry dependency.
    /// @param  feeRegistry_ Fee registry dependency to validate.
    function _validateFeeRegistry(address feeRegistry_) internal view {
        if (!ERC165Checker.supportsInterface(feeRegistry_, type(IOnlendFeeRegistry).interfaceId)) {
            revert InvalidFeeRegistry(feeRegistry_);
        }
    }

    /// @notice Reads the Onlend fee configuration that applies to this pool from the fee registry.
    function _updateOnlendFeeConfig() private {
        (uint16 fixedFeeBps, uint16 splitFeeBps) = _feeRegistry.feeConfig(address(this));
        if (fixedFeeBps == _fixedFeeBps && splitFeeBps == _splitFeeBps) return;

        _fixedFeeBps = fixedFeeBps;
        _splitFeeBps = splitFeeBps;

        emit OnlendFeeConfigUpdated(fixedFeeBps, splitFeeBps);
    }

    /// @notice Returns the operator and Onlend fee shares on interest accrued since the last pool operation.
    /// @return operatorFeeShares Shares the pending operator fee buys, or zero when no interest is pending.
    /// @return onlendFeeShares   Shares the pending Onlend fee buys, or zero when no interest is pending.
    function _pendingFeeShares() private view returns (uint256 operatorFeeShares, uint256 onlendFeeShares) {
        (uint256 accrued, uint256 retained) = _debtToken.pendingInterest();
        if (accrued == 0) return (0, 0);

        (,, operatorFeeShares, onlendFeeShares) = _feeShares(accrued, retained);
    }

    /// @notice Splits accrued interest into the operator's and Onlend's fees and converts each into the pool shares
    ///         that claim it.
    /// @dev Both fees are already included in total debt, so converting them at the post-accrual rate would price them
    ///      against assets they are themselves part of. Subtracting both gives the value the pre-existing share base is
    ///      entitled to, and pricing both against that same base means neither dilutes the other. Rounding down leaves
    ///      any remainder with depositors.
    /// @param  accrued  Interest accrued, in underlying assets.
    /// @param  retained Part of `accrued` retained under the retention rate, in underlying assets.
    /// @return operatorFee       Operator's fee on the accrued interest, in underlying assets.
    /// @return onlendFee         Onlend's fee on the accrued interest, in underlying assets.
    /// @return operatorFeeShares Shares the operator's fee buys at the price before it is counted.
    /// @return onlendFeeShares   Shares Onlend's fee buys at the price before it is counted.
    function _feeShares(uint256 accrued, uint256 retained)
        private
        view
        returns (uint256 operatorFee, uint256 onlendFee, uint256 operatorFeeShares, uint256 onlendFeeShares)
    {
        (operatorFee, onlendFee) = InterestMath.calcFees(accrued, retained, _fixedFeeBps, _splitFeeBps);

        uint256 supply = _storedSupply();
        uint256 assets = totalAssets() - operatorFee - onlendFee;

        /// @dev Fees whose shares would take total supply past what a conversion can price against are left with
        ///      depositors. Checked before converting, as the conversion itself would overflow first. Checking both
        ///      fees together covers each conversion, since the floored parts never exceed the floored whole.
        if (!ShareMath.sharesFit(operatorFee + onlendFee, supply, assets)) return (0, 0, 0, 0);

        operatorFeeShares = ShareMath.toShares(operatorFee, supply, assets, Math.Rounding.Floor);
        onlendFeeShares = ShareMath.toShares(onlendFee, supply, assets, Math.Rounding.Floor);
    }

    /// @notice Returns the shares the pool has already issued, held, operator fee and Onlend fee alike.
    /// @dev The base every fee conversion prices against. Excludes fees on interest accrued since the last pool
    ///      operation, so a pending fee and that same fee once booked buy the same number of shares.
    /// @return Shares issued as of the last accrual.
    function _storedSupply() private view returns (uint256) {
        return ERC20Upgradeable.totalSupply() + _storedOperatorFeeShares + _storedOnlendFeeShares;
    }
}
```

### src/pool/abstract/Collateralisable.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {ICollateralToken} from "../collateral/interfaces/ICollateralToken.sol";
import {ICollateralisable} from "../interfaces/ICollateralisable.sol";
import {BasePool} from "./BasePool.sol";

/// @title Collateralisable
/// @notice Gives a pool the ability to hold positions that back a loan. See {ICollateralisable}.
/// @dev Owns the collateral token dependency and reports what it represents. The collateral entry points and their
///      hooks live in `BasePool`; an inheriting pool supplies the accounting and asset movement behind them, which
///      differs by how the pool represents a position.
abstract contract Collateralisable is ICollateralisable, BasePool {
    /// @notice Collateral token representing the positions this pool holds.
    ICollateralToken internal _collateralToken;

    /// @notice Reverts when collateral arguments are invalid for the concrete pool.
    error InvalidCollateralArgs();

    /// @notice Reverts when a collateral token does not support `ICollateralToken`.
    /// @param collateralToken Invalid collateral token address.
    error InvalidCollateralToken(address collateralToken);

    /// @notice Initializes the collateral token dependency for an inheriting pool.
    /// @dev Must be called from the concrete pool's initializer. Grants no roles.
    /// @param collateralToken_ Collateral token associated with this pool.
    /// @param assetDecimals Decimals the collateral token must report, being those of the pool's underlying asset.
    function _initializeCollateralisable(address collateralToken_, uint8 assetDecimals) internal onlyInitializing {
        _validateCollateralToken(collateralToken_);
        _validateTokenDecimals(collateralToken_, assetDecimals);

        _collateralToken = ICollateralToken(collateralToken_);
    }

    /// @inheritdoc ICollateralisable
    function collateralToken() external view returns (address) {
        return address(_collateralToken);
    }

    /// @inheritdoc BasePool
    function totalCollateral() public view virtual override(BasePool) returns (uint256) {
        return _collateralToken.totalCollateral();
    }

    /// @inheritdoc BasePool
    function collateralOf(address account) public view virtual override(BasePool) returns (uint256) {
        return _collateralToken.collateralBalanceOf(account);
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view virtual override returns (bool) {
        return interfaceId == type(ICollateralisable).interfaceId || super.supportsInterface(interfaceId);
    }

    /// @notice Validates a collateral token dependency.
    /// @param collateralToken_ Collateral token dependency to validate.
    function _validateCollateralToken(address collateralToken_) internal view {
        if (!ERC165Checker.supportsInterface(collateralToken_, type(ICollateralToken).interfaceId)) {
            revert InvalidCollateralToken(collateralToken_);
        }
    }
}
```

### src/pool/abstract/FlashLendable.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC3156FlashBorrower} from "@openzeppelin/contracts/interfaces/IERC3156FlashBorrower.sol";
import {IERC3156FlashLender} from "@openzeppelin/contracts/interfaces/IERC3156FlashLender.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/// @title FlashLendable
/// @notice Abstract contract that lets inheriting contracts offer fee-free ERC-3156 flash loans of a single token.
/// @dev Provides an internal initializer for EIP-1167-compatible inheriting contracts. The inheriting contract names
///      the token it lends through `_flashLoanToken`.
abstract contract FlashLendable is IERC3156FlashLender, AccessControlEnumerableUpgradeable {
    /// @notice Role allowed to enable and disable flash loans.
    bytes32 public constant FLASH_LOAN_CONFIG_ROLE = keccak256("FLASH_LOAN_CONFIG_ROLE");

    /// @notice Whether flash loans are currently offered.
    bool private _flashLoansEnabled;

    /// @notice Emitted when flash loans are enabled or disabled.
    /// @param enabled New flash loan status; true if enabled, false if disabled.
    event FlashLoansEnabledSet(bool enabled);

    /// @notice Emitted when a flash loan is repaid.
    /// @param initiator Account that requested the flash loan.
    /// @param receiver Receiver the flash loan was lent to and repaid by.
    /// @param token Token lent.
    /// @param amount Amount of `token` lent.
    event FlashLoan(address indexed initiator, address indexed receiver, address indexed token, uint256 amount);

    /// @notice Reverts when setting flash loans to the status they already have.
    /// @param enabled The unchanged flash loan status.
    error FlashLoansEnabledUnchanged(bool enabled);

    /// @notice Reverts when requesting a flash loan while flash loans are disabled.
    error FlashLoansDisabled();

    /// @notice Reverts when requesting a flash loan of zero.
    error ZeroFlashLoanAmount();

    /// @notice Reverts when requesting a flash loan of, or its fee for, a token other than the flash loan token.
    /// @param token Unsupported token.
    error ERC3156UnsupportedToken(address token);

    /// @notice Reverts when requesting a flash loan larger than can currently be lent.
    /// @param maxLoan Largest flash loan that can currently be made.
    error ERC3156ExceededMaxLoan(uint256 maxLoan);

    /// @notice Reverts when a flash loan receiver does not return the ERC-3156 callback success value.
    /// @param receiver Receiver that rejected the loan.
    error ERC3156InvalidReceiver(address receiver);

    /// @notice Initializes FlashLendable state for an inheriting contract.
    /// @dev Must be called from the inheriting contract's initializer, which is also responsible for initializing
    ///      access control and granting `DEFAULT_ADMIN_ROLE`.
    /// @param flashLoanConfigurator Initial flash loan config role member.
    /// @param initialFlashLoansEnabled Whether flash loans start enabled.
    function _initializeFlashLendable(address flashLoanConfigurator, bool initialFlashLoansEnabled)
        internal
        onlyInitializing
    {
        if (flashLoanConfigurator != address(0)) _grantRole(FLASH_LOAN_CONFIG_ROLE, flashLoanConfigurator);

        _setFlashLoansEnabled(initialFlashLoansEnabled);
    }

    /// @notice Enables or disables flash loans.
    /// @dev Reverts if flash loans already have the requested status.
    /// @param enabled True to enable flash loans, false to disable them.
    function setFlashLoansEnabled(bool enabled) external onlyRole(FLASH_LOAN_CONFIG_ROLE) {
        if (enabled == _flashLoansEnabled) revert FlashLoansEnabledUnchanged(enabled);

        _setFlashLoansEnabled(enabled);
    }

    /// @notice Returns whether flash loans are currently offered.
    /// @return True if flash loans are enabled.
    function flashLoansEnabled() external view returns (bool) {
        return _flashLoansEnabled;
    }

    /// @inheritdoc IERC3156FlashLender
    /// @dev Always zero for the flash loan token. Reverts for any other token, as ERC-3156 requires.
    function flashFee(address token, uint256) external view override(IERC3156FlashLender) returns (uint256) {
        if (token != _flashLoanToken()) revert ERC3156UnsupportedToken(token);
        return 0;
    }

    /// @inheritdoc IERC3156FlashLender
    /// @dev Lends out of this contract's balance. Reentrancy is permitted, so repayment is pulled from `receiver`
    ///      rather than inferred from the balance after the callback, which tokens credited through a reentrant call
    ///      would also satisfy. The fee is always zero. Emits `FlashLoan` once the loan is repaid.
    function flashLoan(IERC3156FlashBorrower receiver, address token, uint256 amount, bytes calldata data)
        public
        virtual
        override(IERC3156FlashLender)
        returns (bool)
    {
        if (!_flashLoansEnabled) revert FlashLoansDisabled();
        if (token != _flashLoanToken()) revert ERC3156UnsupportedToken(token);
        if (amount == 0) revert ZeroFlashLoanAmount();
        uint256 maxLoan = maxFlashLoan(token);
        if (amount > maxLoan) revert ERC3156ExceededMaxLoan(maxLoan);

        SafeERC20.safeTransfer(IERC20(token), address(receiver), amount);
        if (receiver.onFlashLoan(msg.sender, token, amount, 0, data) != keccak256("ERC3156FlashBorrower.onFlashLoan")) {
            revert ERC3156InvalidReceiver(address(receiver));
        }
        // `receiver` accepted the loan by returning the callback success value and approves its repayment.
        // slither-disable-next-line arbitrary-send-erc20
        SafeERC20.safeTransferFrom(IERC20(token), address(receiver), address(this), amount);

        emit FlashLoan(msg.sender, address(receiver), token, amount);

        return true;
    }

    /// @inheritdoc IERC3156FlashLender
    /// @dev This contract's whole balance of the flash loan token while flash loans are enabled, since a flash loan
    ///      returns what it lends within the same transaction. Zero while flash loans are disabled and for any other
    ///      token.
    function maxFlashLoan(address token) public view override(IERC3156FlashLender) returns (uint256) {
        if (!_flashLoansEnabled || token != _flashLoanToken()) return 0;

        return IERC20(token).balanceOf(address(this));
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view virtual override returns (bool) {
        return interfaceId == type(IERC3156FlashLender).interfaceId || super.supportsInterface(interfaceId);
    }

    /// @notice Sets whether flash loans are offered.
    /// @param enabled True to enable flash loans, false to disable them.
    function _setFlashLoansEnabled(bool enabled) internal {
        _flashLoansEnabled = enabled;
        emit FlashLoansEnabledSet(enabled);
    }

    /// @notice Returns the only token that can be flash loaned.
    /// @return Flash loan token.
    function _flashLoanToken() internal view virtual returns (address);
}
```

### src/pool/BorrowablePool.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {Borrowable} from "./abstract/Borrowable.sol";

/// @title  BorrowablePool
/// @notice ERC-4626 pool whose deposited assets can be borrowed through LendingCore.
/// @dev    Supply and borrow only: the pool issues no collateral positions, so the collateral operations revert
///         `FunctionNotAvailable` and `totalCollateral()` reads zero. Depositors hold ordinary ERC-4626 shares, which
///         cannot back a loan on this pool.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract BorrowablePool is Borrowable {
    /// @notice Emitted once when the pool is initialised, naming the contracts it is bound to.
    /// @param lendingCore LendingCore allowed to execute pool operations.
    /// @param asset Underlying asset the pool lends.
    /// @param debtToken Token tracking debt positions.
    event PoolInitialised(address indexed lendingCore, address indexed asset, address debtToken);

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a borrowable pool clone with its debt token.
    /// @dev Callable once per clone.
    /// @param  defaultAdmin            Initial default admin role member.
    /// @param  hookUpdater              Initial hook updater role member.
    /// @param  flashLoanConfigurator    Initial flash loan config role member.
    /// @param  operatorFeeConfigurator  Initial operator fee config role member.
    /// @param  initialHookReceiver      Initial hook receiver, or the zero address to disable hooks.
    /// @param  initialBeforeHookBitmap  Initial before-hook bitmap.
    /// @param  initialAfterHookBitmap   Initial after-hook bitmap.
    /// @param  lendingCore_             LendingCore address authorized to execute pool operations.
    /// @param  initialFlashLoansEnabled Whether flash loans start enabled.
    /// @param  asset_                   Underlying asset managed by the ERC-4626 vault.
    /// @param  name_                    Pool share token name.
    /// @param  symbol_                  Pool share token symbol.
    /// @param  debtToken_               Debt token associated with this pool.
    /// @param  feeRegistry_             Registry the Onlend fee configuration and fee recipient are read from.
    /// @param  operatorFeeRecipient_    Initial account the operator's fee shares are minted to.
    function initialize(
        address defaultAdmin,
        address hookUpdater,
        address flashLoanConfigurator,
        address operatorFeeConfigurator,
        address initialHookReceiver,
        uint256 initialBeforeHookBitmap,
        uint256 initialAfterHookBitmap,
        address lendingCore_,
        bool initialFlashLoansEnabled,
        IERC20Metadata asset_,
        string calldata name_,
        string calldata symbol_,
        address debtToken_,
        address feeRegistry_,
        address operatorFeeRecipient_
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializePool(
            hookUpdater,
            flashLoanConfigurator,
            initialHookReceiver,
            initialBeforeHookBitmap,
            initialAfterHookBitmap,
            lendingCore_,
            initialFlashLoansEnabled
        );
        _initializeBorrowable(
            operatorFeeConfigurator, asset_, name_, symbol_, debtToken_, feeRegistry_, operatorFeeRecipient_
        );

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);

        emit PoolInitialised(lendingCore_, address(asset_), debtToken_);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "BorrowablePool";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }
}
```

### src/pool/collateral/abstract/CollateralToken.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {ICollateralToken} from "../interfaces/ICollateralToken.sol";

/// @title  CollateralToken
/// @notice Non-transferable ERC-20 representing an account's collateral position in a pool.
/// @dev    `transfer`, `transferFrom` and `approve` revert unconditionally; balances only change via `mint`/`burn` by
///         the pool.
abstract contract CollateralToken is ICollateralToken, ERC20Upgradeable {
    /// @notice Pool contract this collateral token belongs to.
    address private _pool;
    /// @notice Decimals this token reports, matching the underlying asset.
    uint8 private _decimals;

    /// @notice Thrown when calling `transfer`, `transferFrom` or `approve`.
    error FunctionNotSupported();

    /// @notice Thrown when calling a pool-only function from an account other than `pool`.
    error NotPoolCaller();

    /// @notice Restricts a function to `pool`.
    modifier onlyPool() {
        if (msg.sender != _pool) revert NotPoolCaller();
        _;
    }

    /// @notice Initializes collateral-token state for an inheriting contract.
    /// @dev Must be called from the concrete collateral token's initializer.
    /// @param  pool_     Pool contract authorised to `mint`/`burn`
    /// @param  name_     Collateral asset name
    /// @param  symbol_   Collateral asset symbol
    /// @param  decimals_ Decimals to report, matching the underlying asset
    function _initializeCollateralToken(address pool_, string memory name_, string memory symbol_, uint8 decimals_)
        internal
        onlyInitializing
    {
        __ERC20_init(name_, symbol_);

        _decimals = decimals_;
        _pool = pool_;
    }

    /// @inheritdoc ICollateralToken
    function mint(address account, uint256 amount) external override(ICollateralToken) onlyPool {
        _mint(account, amount);
    }

    /// @inheritdoc ICollateralToken
    function burn(address account, uint256 amount) external override(ICollateralToken) onlyPool {
        _burn(account, amount);
    }

    /// @inheritdoc ICollateralToken
    function pool() public view returns (address) {
        return _pool;
    }

    /// @notice Number of decimals, matching the underlying asset.
    /// @return Decimals set during initialization
    function decimals() public view override(ERC20Upgradeable) returns (uint8) {
        return _decimals;
    }

    /// @notice Always reverts; collateral tokens are non-transferable.
    function transfer(address, uint256) public pure override(IERC20, ERC20Upgradeable) returns (bool) {
        revert FunctionNotSupported();
    }

    /// @notice Always reverts; collateral tokens are non-transferable.
    function transferFrom(address, address, uint256) public pure override(IERC20, ERC20Upgradeable) returns (bool) {
        revert FunctionNotSupported();
    }

    /// @notice Always reverts; collateral tokens are non-transferable.
    function approve(address, uint256) public pure override(IERC20, ERC20Upgradeable) returns (bool) {
        revert FunctionNotSupported();
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public pure override(IERC165) returns (bool) {
        return interfaceId == type(ICollateralToken).interfaceId || interfaceId == type(IERC20).interfaceId
            || interfaceId == type(IVersioned).interfaceId || interfaceId == type(IERC165).interfaceId;
    }
}
```

### src/pool/collateral/BorrowableCollateralToken.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {CollateralToken} from "./abstract/CollateralToken.sol";
import {ICollateralToken} from "./interfaces/ICollateralToken.sol";

/// @title  BorrowableCollateralToken
/// @notice Collateral token for borrowable pool.
/// @dev    `balanceOf` holds ERC-4626 shares, not asset amounts; `collateralBalanceOf` converts shares to assets via
///         the pool.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract BorrowableCollateralToken is CollateralToken {
    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a borrowable collateral token clone.
    /// @dev Callable once per clone.
    /// @param pool_ Pool contract authorised to `mint`/`burn`.
    /// @param name_ Collateral token name.
    /// @param symbol_ Collateral token symbol.
    /// @param decimals_ Decimals to report, matching the underlying asset.
    function initialize(address pool_, string calldata name_, string calldata symbol_, uint8 decimals_)
        external
        initializer
    {
        _initializeCollateralToken(pool_, name_, symbol_, decimals_);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "BorrowableCollateralToken";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc ICollateralToken
    function collateralBalanceOf(address account) public view override(ICollateralToken) returns (uint256) {
        return IERC4626(pool()).convertToAssets(ERC20Upgradeable.balanceOf(account));
    }

    /// @inheritdoc ICollateralToken
    function totalCollateral() public view override(ICollateralToken) returns (uint256) {
        return IERC4626(pool()).convertToAssets(ERC20Upgradeable.totalSupply());
    }
}
```

### src/pool/CollateralisableBorrowablePool.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {UtilsLib} from "../lib/UtilsLib.sol";
import {BasePool} from "./abstract/BasePool.sol";
import {Borrowable} from "./abstract/Borrowable.sol";
import {Collateralisable} from "./abstract/Collateralisable.sol";

/// @title  CollateralisableBorrowablePool
/// @notice ERC-4626 pool whose deposited assets can be borrowed through LendingCore and whose positions can back a
///         loan.
/// @dev    Collateral positions are escrowed as the pool's own ERC-4626 shares: a deposit mints shares to this contract
///         and an equal amount of collateral token to the depositor, so collateral earns the deposit rate like any
///         other share balance. See `Borrowable` for the supply and debt accounting.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract CollateralisableBorrowablePool is Borrowable, Collateralisable {
    /// @notice Emitted once when the pool is initialised, naming the contracts it is bound to.
    /// @param lendingCore LendingCore allowed to execute pool operations.
    /// @param asset Underlying asset the pool lends and holds as collateral.
    /// @param collateralToken Token tracking collateral positions.
    /// @param debtToken Token tracking debt positions.
    event PoolInitialised(
        address indexed lendingCore, address indexed asset, address collateralToken, address debtToken
    );

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a collateralisable borrowable pool clone with its collateral and debt tokens.
    /// @dev Callable once per clone.
    /// @param  defaultAdmin            Initial default admin role member.
    /// @param  hookUpdater              Initial hook updater role member.
    /// @param  flashLoanConfigurator    Initial flash loan config role member.
    /// @param  operatorFeeConfigurator  Initial operator fee config role member.
    /// @param  initialHookReceiver      Initial hook receiver, or the zero address to disable hooks.
    /// @param  initialBeforeHookBitmap  Initial before-hook bitmap.
    /// @param  initialAfterHookBitmap   Initial after-hook bitmap.
    /// @param  lendingCore_             LendingCore address authorized to execute pool operations.
    /// @param  initialFlashLoansEnabled Whether flash loans start enabled.
    /// @param  asset_                   Underlying asset managed by the ERC-4626 vault.
    /// @param  name_                    Pool share token name.
    /// @param  symbol_                  Pool share token symbol.
    /// @param  collateralToken_         Collateral token associated with this pool.
    /// @param  debtToken_               Debt token associated with this pool.
    /// @param  feeRegistry_             Registry the Onlend fee configuration and fee recipient are read from.
    /// @param  operatorFeeRecipient_    Initial account the operator's fee shares are minted to.
    function initialize(
        address defaultAdmin,
        address hookUpdater,
        address flashLoanConfigurator,
        address operatorFeeConfigurator,
        address initialHookReceiver,
        uint256 initialBeforeHookBitmap,
        uint256 initialAfterHookBitmap,
        address lendingCore_,
        bool initialFlashLoansEnabled,
        IERC20Metadata asset_,
        string calldata name_,
        string calldata symbol_,
        address collateralToken_,
        address debtToken_,
        address feeRegistry_,
        address operatorFeeRecipient_
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializePool(
            hookUpdater,
            flashLoanConfigurator,
            initialHookReceiver,
            initialBeforeHookBitmap,
            initialAfterHookBitmap,
            lendingCore_,
            initialFlashLoansEnabled
        );
        _initializeCollateralisable(collateralToken_, asset_.decimals());
        _initializeBorrowable(
            operatorFeeConfigurator, asset_, name_, symbol_, debtToken_, feeRegistry_, operatorFeeRecipient_
        );

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);

        emit PoolInitialised(lendingCore_, address(asset_), collateralToken_, debtToken_);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "CollateralisableBorrowablePool";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function asset() public view override(BasePool, Borrowable) returns (address) {
        return Borrowable.asset();
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function totalAssets() public view override(BasePool, Borrowable) returns (uint256) {
        return Borrowable.totalAssets();
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function totalCollateral() public view override(BasePool, Collateralisable) returns (uint256) {
        return Collateralisable.totalCollateral();
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function totalDebt() public view override(BasePool, Borrowable) returns (uint256) {
        return Borrowable.totalDebt();
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function collateralOf(address account) public view override(BasePool, Collateralisable) returns (uint256) {
        return Collateralisable.collateralOf(account);
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function debtOf(address account) public view override(BasePool, Borrowable) returns (uint256) {
        return Borrowable.debtOf(account);
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view override(Borrowable, Collateralisable) returns (bool) {
        return super.supportsInterface(interfaceId);
    }

    /// @notice Applies borrowable collateral deposit accounting.
    /// @dev Exactly one of `assets` or `shares` must be non-zero. The other amount is calculated after interest is
    ///      accrued. Pool shares are minted to this contract as escrow and matching collateral tokens are minted to
    ///      `receiver`.
    /// @param  caller   Account providing the underlying assets.
    /// @param  assets   Underlying amount to deposit, or zero when specifying `shares`.
    /// @param  shares   Collateral share amount to mint, or zero when specifying `assets`.
    /// @param  receiver Account receiving the collateral tokens.
    /// @return Underlying deposited and pool shares minted, with the derived one of the two filled in.
    function _depositCollateral(address caller, uint256 assets, uint256 shares, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        /// @dev Caller must specify exactly one of `assets` or `shares`; the other is derived.
        if (!UtilsLib.exactlyOneZero(assets, shares)) revert InvalidCollateralArgs();

        _accrueInterest();

        if (assets > 0) {
            uint256 maxAssets = maxDeposit(address(this));
            if (assets > maxAssets) revert ERC4626ExceededMaxDeposit(address(this), assets, maxAssets);
            shares = previewDeposit(assets);
        } else {
            uint256 maxShares = maxMint(address(this));
            if (shares > maxShares) revert ERC4626ExceededMaxMint(address(this), shares, maxShares);
            assets = previewMint(shares);
        }

        /// @dev Mint share tokens to itself to act as an escrow, and mint the receiver an equal amount of collateral
        ///      token.
        _deposit(caller, address(this), assets, shares);
        _collateralToken.mint(receiver, shares);

        _updateInterestRates();

        return (assets, shares);
    }

    /// @notice Applies borrowable collateral withdrawal accounting.
    /// @dev Exactly one of `assets` or `shares` must be non-zero. The other amount is calculated after interest is
    ///      accrued. Collateral tokens and the matching escrowed pool shares are burned before transferring the
    ///      underlying to `receiver`.
    /// @param  caller   Account whose collateral tokens are burned.
    /// @param  assets   Underlying amount to withdraw, or zero when specifying `shares`.
    /// @param  shares   Collateral share amount to redeem, or zero when specifying `assets`.
    /// @param  receiver Account receiving the underlying assets.
    /// @return Underlying withdrawn and pool shares burned, with the derived one of the two filled in.
    function _withdrawCollateral(address caller, uint256 assets, uint256 shares, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        /// @dev Caller must specify exactly one of `assets` or `shares`; the other is derived.
        if (!UtilsLib.exactlyOneZero(assets, shares)) revert InvalidCollateralArgs();

        _accrueInterest();

        if (assets > 0) {
            uint256 maxAssets = maxWithdraw(address(this));
            if (assets > maxAssets) revert ERC4626ExceededMaxWithdraw(address(this), assets, maxAssets);
            shares = previewWithdraw(assets);
        } else {
            uint256 maxShares = maxRedeem(address(this));
            if (shares > maxShares) revert ERC4626ExceededMaxRedeem(address(this), shares, maxShares);
            assets = previewRedeem(shares);
        }

        /// @dev Burn the caller's collateral tokens and the escrowed share tokens, returning the underlying assets to
        ///      the receiver.
        _collateralToken.burn(caller, shares);
        _withdraw(address(this), receiver, address(this), assets, shares);

        _updateInterestRates();

        return (assets, shares);
    }

    /// @notice Applies borrowable collateral seizure accounting.
    /// @dev Hands the escrowed pool shares themselves to `receiver` instead of redeeming them for underlying: the
    ///      seizure moves the position rather than exiting it, so it never draws on idle liquidity. A liquidation is
    ///      therefore not blocked by the pool being lent out. The shares are priced after interest is accrued and
    ///      rounded up.
    /// @param  violator Account whose collateral tokens are burned.
    /// @param  assets   Underlying amount to seize; the escrowed shares it prices to are transferred.
    /// @param  receiver Account receiving the escrowed pool shares.
    /// @return Underlying the seizure was priced at and the escrowed pool shares handed to `receiver`.
    function _seizeCollateral(address violator, uint256 assets, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        /// @dev Seizures are underlying-denominated, so an amount is always required.
        if (assets == 0) revert InvalidCollateralArgs();

        _accrueInterest();

        uint256 shares = previewWithdraw(assets);

        /// @dev Burn the violator's collateral tokens and transfer the escrowed share tokens to the receiver.
        _collateralToken.burn(violator, shares);
        ERC20Upgradeable._transfer(address(this), receiver, shares);

        _updateInterestRates();

        return (assets, shares);
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function _borrow(address caller, uint256 amount, address receiver) internal override(BasePool, Borrowable) {
        Borrowable._borrow(caller, amount, receiver);
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function _repay(address caller, uint256 amount, address receiver)
        internal
        override(BasePool, Borrowable)
        returns (uint256)
    {
        return Borrowable._repay(caller, amount, receiver);
    }

    /// @inheritdoc BasePool
    /// @dev Disambiguates `BasePool`'s declaration from the capability that implements it.
    function _writeOffDebt(address account) internal override(BasePool, Borrowable) returns (uint256) {
        return Borrowable._writeOffDebt(account);
    }
}
```

### src/pool/CollateralisablePool.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {IVersioned} from "../interfaces/IVersioned.sol";
import {BasePool} from "./abstract/BasePool.sol";
import {Collateralisable} from "./abstract/Collateralisable.sol";

/// @title CollateralisablePool
/// @notice Protected collateral pool controlled by LendingCore.
/// @dev Holds collateral 1:1 in the underlying asset. Protected deposits are not borrowable and do not accrue
///      pool-level interest. They can still be flash loaned while flash loans are enabled.
///      Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract CollateralisablePool is Collateralisable {
    IERC20Metadata private _asset;

    /// @notice Emitted once when the pool is initialised, naming the contracts it is bound to.
    /// @param lendingCore LendingCore allowed to execute pool operations.
    /// @param asset Underlying asset the pool holds as collateral.
    /// @param collateralToken Token tracking collateral positions.
    event PoolInitialised(address indexed lendingCore, address indexed asset, address collateralToken);

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a collateralisable pool clone with its collateral token.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param hookUpdater Initial hook updater role member.
    /// @param flashLoanConfigurator Initial flash loan config role member.
    /// @param initialHookReceiver Initial hook receiver, or the zero address to disable hooks.
    /// @param initialBeforeHookBitmap Initial before-hook bitmap.
    /// @param initialAfterHookBitmap Initial after-hook bitmap.
    /// @param lendingCore_ LendingCore address authorized to execute pool operations.
    /// @param initialFlashLoansEnabled Whether flash loans start enabled.
    /// @param asset_ Underlying asset held by the pool.
    /// @param collateralToken_ Collateral token associated with this pool.
    function initialize(
        address defaultAdmin,
        address hookUpdater,
        address flashLoanConfigurator,
        address initialHookReceiver,
        uint256 initialBeforeHookBitmap,
        uint256 initialAfterHookBitmap,
        address lendingCore_,
        bool initialFlashLoansEnabled,
        IERC20Metadata asset_,
        address collateralToken_
    ) external initializer {
        __AccessControlEnumerable_init();
        _initializePool(
            hookUpdater,
            flashLoanConfigurator,
            initialHookReceiver,
            initialBeforeHookBitmap,
            initialAfterHookBitmap,
            lendingCore_,
            initialFlashLoansEnabled
        );
        _initializeCollateralisable(collateralToken_, asset_.decimals());

        _asset = asset_;

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);

        emit PoolInitialised(lendingCore_, address(asset_), collateralToken_);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "CollateralisablePool";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc BasePool
    function asset() public view override(BasePool) returns (address) {
        return address(_asset);
    }

    /// @inheritdoc BasePool
    /// @dev All assets accounted for by a collateralisable pool are collateral, so this equals `totalCollateral()`.
    function totalAssets() public view override(BasePool) returns (uint256) {
        return totalCollateral();
    }

    /// @notice Applies protected collateral deposit accounting.
    /// @dev Protected pools only support underlying-denominated collateral requests: `assets` must be non-zero and
    ///      `shares` must be zero.
    /// @param caller Account providing the collateral assets.
    /// @param assets Collateral amount denominated in underlying units.
    /// @param shares Must be zero for protected pools.
    /// @param receiver Account whose loan is credited with the collateral.
    /// @return Underlying deposited and a zero share amount, the pool having no shares to derive.
    function _depositCollateral(address caller, uint256 assets, uint256 shares, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        /// @dev There are no share tokens, so only `assets` amounts are supported and `shares` must be zero.
        if (assets == 0 || shares != 0) revert InvalidCollateralArgs();

        // LendingCore binds `caller` to the account providing the collateral assets.
        // slither-disable-next-line arbitrary-send-erc20
        SafeERC20.safeTransferFrom(_asset, caller, address(this), assets);
        _collateralToken.mint(receiver, assets);

        return (assets, 0);
    }

    /// @notice Applies protected collateral withdrawal accounting.
    /// @dev Protected pools only support underlying-denominated collateral requests: `assets` must be non-zero and
    ///      `shares` must be zero.
    /// @param caller Account whose collateral position is debited.
    /// @param assets Collateral amount denominated in underlying units.
    /// @param shares Must be zero for protected pools.
    /// @param receiver Account that receives the withdrawn underlying.
    /// @return Underlying withdrawn and a zero share amount, the pool having no shares to derive.
    function _withdrawCollateral(address caller, uint256 assets, uint256 shares, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        /// @dev There are no share tokens, so only `assets` amounts are supported and `shares` must be zero.
        if (assets == 0 || shares != 0) revert InvalidCollateralArgs();

        _collateralToken.burn(caller, assets);
        SafeERC20.safeTransfer(_asset, receiver, assets);

        return (assets, 0);
    }

    /// @notice Applies protected collateral seizure accounting.
    /// @dev Identical to a withdrawal: protected assets are never lent to borrowers, so outside a flash loan's callback
    ///      the pool always holds the underlying a collateral position is worth and a seizure cannot be short of
    ///      liquidity to settle in.
    /// @param violator Account whose collateral position is debited.
    /// @param assets Collateral amount to seize, denominated in underlying units.
    /// @param receiver Account that receives the seized underlying.
    /// @return Underlying seized and a zero share amount, the seizure being settled in underlying.
    function _seizeCollateral(address violator, uint256 assets, address receiver)
        internal
        override(BasePool)
        returns (uint256, uint256)
    {
        return _withdrawCollateral(violator, assets, 0, receiver);
    }
}
```

### src/pool/collateral/ProtectedCollateralToken.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {CollateralToken} from "./abstract/CollateralToken.sol";
import {ICollateralToken} from "./interfaces/ICollateralToken.sol";

/// @title  ProtectedCollateralToken
/// @notice Collateral token for non-borrowable pool.
/// @dev    `balanceOf` holds asset amounts 1:1; `collateralBalanceOf` is a direct passthrough.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract ProtectedCollateralToken is CollateralToken {
    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a protected collateral token clone.
    /// @dev Callable once per clone.
    /// @param pool_ Pool contract authorised to `mint`/`burn`.
    /// @param name_ Collateral token name.
    /// @param symbol_ Collateral token symbol.
    /// @param decimals_ Decimals to report, matching the underlying asset.
    function initialize(address pool_, string calldata name_, string calldata symbol_, uint8 decimals_)
        external
        initializer
    {
        _initializeCollateralToken(pool_, name_, symbol_, decimals_);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "ProtectedCollateralToken";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc ICollateralToken
    function collateralBalanceOf(address account) public view override(ICollateralToken) returns (uint256) {
        return balanceOf(account);
    }

    /// @inheritdoc ICollateralToken
    function totalCollateral() public view override(ICollateralToken) returns (uint256) {
        return totalSupply();
    }
}
```

### src/pool/debt/abstract/DebtToken.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../../interfaces/IVersioned.sol";
import {IDebtToken} from "../interfaces/IDebtToken.sol";

/// @title  DebtToken
/// @notice Non-transferable ERC-20 representing an account's debt position in a pool.
/// @dev    `transfer`, `transferFrom` and `approve` revert unconditionally; balances only change via pool-only
///         functions.
abstract contract DebtToken is IDebtToken, ERC20Upgradeable {
    /// @notice Pool contract this debt token belongs to.
    address private _pool;
    /// @notice Decimals this token reports, matching the underlying asset.
    uint8 private _decimals;

    /// @notice Thrown when calling `transfer`, `transferFrom` or `approve`.
    error FunctionNotSupported();
    /// @notice Thrown when calling a pool-only function from an account other than `pool`.
    error NotPoolCaller();
    /// @notice Thrown when minting or burning a zero amount.
    error ZeroAmount();

    /// @notice Restricts a function to `pool`.
    modifier onlyPool() {
        if (msg.sender != _pool) revert NotPoolCaller();
        _;
    }

    /// @notice Initializes debt-token state for an inheriting contract.
    /// @dev Must be called from the concrete debt token's initializer.
    /// @param  pool_     Pool contract authorised to manage debt
    /// @param  name_     Debt token name
    /// @param  symbol_   Debt token symbol
    /// @param  decimals_ Decimals to report, matching the underlying asset
    function _initializeDebtToken(address pool_, string memory name_, string memory symbol_, uint8 decimals_)
        internal
        onlyInitializing
    {
        __ERC20_init(name_, symbol_);

        _pool = pool_;
        _decimals = decimals_;
    }

    /// @inheritdoc IDebtToken
    function accrueInterest() external override(IDebtToken) onlyPool returns (uint256 accrued, uint256 retained) {
        (accrued, retained) = _accrueInterest();
    }

    /// @inheritdoc IDebtToken
    function syncAccount(address account) external override(IDebtToken) onlyPool {
        _syncAccount(account);
    }

    /// @inheritdoc IDebtToken
    function updateBorrowRates(uint256 idleLiquidity) external override(IDebtToken) onlyPool {
        _updateBorrowRates(idleLiquidity);
    }

    /// @inheritdoc IDebtToken
    /// @dev Reverts with `ZeroAmount` if `amount` is zero.
    function mint(address account, uint256 amount) external override(IDebtToken) onlyPool {
        if (amount == 0) revert ZeroAmount();
        _mintDebt(account, amount);
    }

    /// @inheritdoc IDebtToken
    /// @dev Reverts with `ZeroAmount` if `amount` is zero.
    function burn(address account, uint256 amount) external override(IDebtToken) onlyPool {
        if (amount == 0) revert ZeroAmount();
        _burnDebt(account, amount);
    }

    /// @inheritdoc IDebtToken
    function pool() external view returns (address) {
        return _pool;
    }

    /// @notice Number of decimals, matching the underlying asset.
    /// @return Decimals set during initialization
    function decimals() public view override(ERC20Upgradeable) returns (uint8) {
        return _decimals;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view virtual override(IERC165) returns (bool) {
        return interfaceId == type(IDebtToken).interfaceId || interfaceId == type(IERC20).interfaceId
            || interfaceId == type(IVersioned).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Always reverts; debt tokens are non-transferable.
    function transfer(address, uint256) public pure override(IERC20, ERC20Upgradeable) returns (bool) {
        revert FunctionNotSupported();
    }

    /// @notice Always reverts; debt tokens are non-transferable.
    function transferFrom(address, address, uint256) public pure override(IERC20, ERC20Upgradeable) returns (bool) {
        revert FunctionNotSupported();
    }

    /// @notice Always reverts; debt tokens are non-transferable.
    function approve(address, uint256) public pure override(IERC20, ERC20Upgradeable) returns (bool) {
        revert FunctionNotSupported();
    }

    function _syncAccount(address account) internal virtual;
    function _accrueInterest() internal virtual returns (uint256 accrued, uint256 retained);
    function _updateBorrowRates(uint256 idleLiquidity) internal virtual;
    function _mintDebt(address account, uint256 amount) internal virtual;
    function _burnDebt(address account, uint256 amount) internal virtual;
}
```

### src/pool/debt/MultiInterestDebtToken.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {MathUtils} from "../../lib/MathUtils.sol";
import {OrderedAddressArray} from "../../lib/OrderedAddressArray.sol";
import {IIRM} from "../irm/interfaces/IIRM.sol";
import {InterestMath} from "../lib/InterestMath.sol";
import {DebtToken} from "./abstract/DebtToken.sol";
import {IDebtToken} from "./interfaces/IDebtToken.sol";

/// @title  MultiInterestDebtToken
/// @notice Debt token whose interest accrues through a set of interest rate models (IRMs), assigning each account to a
///         single IRM and tracking its debt against that IRM's compounding borrow index.
/// @dev    Each account holding debt is assigned to exactly one IRM, so instead of tracking per-loan rates the token
///         aggregates debt into per-IRM buckets — this keeps deposit-rate accrual O(#IRMs) rather than O(#loans).
///
///         Every supported IRM lives in `_supportedIrmIds`, which is what accounting iterates — deprecated IRMs keep
///         accruing. Active IRMs additionally live in `_activeIrmIds` ordered by priority (lower index = higher
///         priority), which is the assignment rule: an account is placed in the highest-priority active IRM whose
///         account-condition it meets. Each `IrmData` carries its own compounding borrow index, borrow rate and
///         retention rate, plus an aggregate `totalScaledDebt`.
///
///         Debt is stored scaled by the assigned IRM's borrow index — the inherited `ERC20` balance holds an account's
///         scaled debt, not the debt it owes — so interest accrues through the index alone and no stored balance is
///         rewritten as it accrues. A bucket's `totalScaledDebt` therefore stays exactly equal to the sum of its
///         accounts' scaled balances, because both sides only ever move by the same integer. `Transfer` events carry
///         the same scaled amounts, so they add up to `scaledBalanceOf` rather than `balanceOf`.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract MultiInterestDebtToken is DebtToken, AccessControlEnumerableUpgradeable {
    using OrderedAddressArray for address[];

    /// @notice Lifecycle status for an IRM.
    enum IrmStatus {
        NONE,
        ACTIVE,
        DEPRECATED
    }

    /// @notice Accounting data for a supported IRM.
    struct IrmData {
        /// @notice IRM lifecycle status.
        IrmStatus status;
        /// @notice Borrow index as of the last update, scaled to 18dp; see `updatedBorrowIndex` for the current value.
        uint256 storedBorrowIndex;
        /// @notice Current borrow rate for this IRM, scaled to 18dp.
        uint256 borrowRate;
        /// @notice Current retention rate for this IRM, scaled to 18dp.
        uint256 retentionRate;
        /// @notice Total scaled debt assigned to this IRM, equal to the sum of its accounts' scaled balances.
        uint256 totalScaledDebt;
    }

    /// @notice Role allowed to add, deprecate, undeprecate and reorder IRMs.
    bytes32 public constant IRM_UPDATER_ROLE = keccak256("IRM_UPDATER_ROLE");
    /// @notice Maximum number of active IRMs that can be checked when assigning accounts.
    uint256 public constant MAX_ACTIVE_IRMS = 32;
    /// @notice Maximum number of supported IRMs that can be accounted for, including deprecated IRMs.
    uint256 public constant MAX_SUPPORTED_IRMS = 64;

    /// @notice Timestamp when borrow indexes were last updated.
    uint256 internal _lastUpdateTs;
    /// @notice Active IRMs ordered by priority.
    address[] internal _activeIrmIds;
    /// @notice All supported IRMs, active and deprecated, in the order they were added.
    address[] internal _supportedIrmIds;
    /// @notice Accounting data of each supported IRM, keyed by IRM address.
    mapping(address irmId => IrmData) internal _irmData;
    /// @notice IRM each account is currently assigned to.
    mapping(address account => address irmId) internal _accountIrmId;

    /// @notice Emitted when an IRM is added.
    /// @param  irm      Added IRM address.
    /// @param  priority Priority where the IRM was inserted.
    event IrmAdded(address indexed irm, uint8 priority);
    /// @notice Emitted when an IRM is deprecated.
    /// @param  irm Deprecated IRM address.
    event IrmDeprecated(address indexed irm);
    /// @notice Emitted when an IRM is undeprecated.
    /// @param  irm      Undeprecated IRM address.
    /// @param  priority Priority where the IRM was inserted.
    event IrmUndeprecated(address indexed irm, uint8 priority);
    /// @notice Emitted when an IRM is removed.
    /// @param  irm Removed IRM address.
    event IrmRemoved(address indexed irm);
    /// @notice Emitted when active IRM priorities are updated.
    /// @param  irmIds Active IRM ids ordered by priority.
    event IrmPrioritiesUpdated(address[] irmIds);
    /// @notice Emitted when an IRM's borrow and retention rates are recomputed.
    /// @dev    Emitted for every supported IRM, deprecated ones included, on each `updateBorrowRates`.
    /// @param  irm           IRM address.
    /// @param  borrowIndex   Borrow index the new rates accrue from, scaled to 18dp.
    /// @param  borrowRate    New borrow rate, scaled to 18dp.
    /// @param  retentionRate New retention rate, scaled to 18dp.
    event IrmRatesUpdated(address indexed irm, uint256 borrowIndex, uint256 borrowRate, uint256 retentionRate);
    /// @notice Emitted when an account is assigned an IRM, moved from one IRM to another along with its debt, or
    ///         unassigned on repaying all of its debt.
    /// @param  account Account whose assignment changed.
    /// @param  oldIrm  IRM the account was assigned to, or the zero address if it was unassigned.
    /// @param  newIrm  IRM the account is now assigned to, or the zero address if it is now unassigned.
    event AccountIrmAssigned(address indexed account, address indexed oldIrm, address indexed newIrm);

    /// @notice Reverts when an IRM is not supported.
    /// @param  irm IRM address that is not supported.
    error IrmNotSupported(address irm);
    /// @notice Reverts when an IRM does not support `IIRM`.
    /// @param  irm Invalid IRM address.
    error InvalidIrm(address irm);
    /// @notice Reverts when an IRM is already registered.
    /// @param  irm Existing IRM address.
    error IrmAlreadyAdded(address irm);
    /// @notice Reverts when the IRM priority is out of bounds.
    /// @param  priority Invalid priority.
    error InvalidIrmPriority(uint8 priority);
    /// @notice Reverts when an operation would exceed the active IRM limit.
    error MaxActiveIrmsReached();
    /// @notice Reverts when adding an IRM would exceed the supported IRM limit.
    error MaxSupportedIrmsReached();
    /// @notice Reverts when an operation requires an active IRM.
    /// @param  irm IRM address that is not active.
    error IrmNotActive(address irm);
    /// @notice Reverts when an operation requires a deprecated IRM.
    /// @param  irm IRM address that is not deprecated.
    error IrmNotDeprecated(address irm);
    /// @notice Reverts when removing an IRM which still holds debt.
    /// @param  irm IRM address holding debt.
    error IrmHasDebt(address irm);
    /// @notice Reverts when a priorities update does not include exactly all active IRMs.
    /// @param  length         Provided IRM ids length.
    /// @param  expectedLength Expected active IRM ids length.
    error InvalidIrmPrioritiesLength(uint256 length, uint256 expectedLength);
    /// @notice Reverts when a priorities update includes the same IRM more than once.
    /// @param  irm Duplicate IRM address.
    error DuplicateIrm(address irm);
    /// @notice Reverts when an operation requires borrow indexes accrued to the current block and they are not.
    error BorrowIndexesStale();
    /// @notice Reverts when no active IRM is applicable to an account.
    error NoApplicableIrmFound();

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a multi-interest debt token clone.
    /// @dev Callable once per clone.
    /// @param  pool_        Pool contract authorised to manage debt.
    /// @param  name_        Debt token name.
    /// @param  symbol_      Debt token symbol.
    /// @param  decimals_    Decimals to report, matching the underlying asset.
    /// @param  defaultAdmin Initial default admin role member.
    /// @param  irmUpdater   Initial IRM updater role member.
    /// @param  irmIds       Initial active IRM ids ordered by priority.
    function initialize(
        address pool_,
        string calldata name_,
        string calldata symbol_,
        uint8 decimals_,
        address defaultAdmin,
        address irmUpdater,
        address[] calldata irmIds
    ) external initializer {
        _initializeDebtToken(pool_, name_, symbol_, decimals_);
        __AccessControlEnumerable_init();

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (irmUpdater != address(0)) _grantRole(IRM_UPDATER_ROLE, irmUpdater);

        for (uint8 priority; priority < irmIds.length; priority++) {
            _addIrm(irmIds[priority], priority);
        }

        _lastUpdateTs = block.timestamp;
    }

    /// @notice Adds an IRM at a priority.
    /// @dev    Lower priorities are evaluated first. Inserting at `priority` places `irm` at that priority and shifts
    ///         the existing IRMs at `priority` and below one position to the right.
    /// @param  irmId    IRM address to add.
    /// @param  priority Priority where the IRM should be inserted.
    function addIrm(address irmId, uint8 priority) external onlyRole(IRM_UPDATER_ROLE) {
        _addIrm(irmId, priority);
    }

    /// @notice Deprecates an IRM so it can no longer be assigned to accounts.
    /// @dev    Deprecated IRMs keep their accounting data for existing accounts.
    /// @param  irmId IRM address to deprecate.
    function deprecateIrm(address irmId) external onlyRole(IRM_UPDATER_ROLE) {
        _requireIrmSupported(irmId);

        (bool found, uint256 index) = _activeIrmIds.indexOf(irmId);
        if (!found) revert IrmNotActive(irmId);

        _activeIrmIds.removeAt(index);
        _irmData[irmId].status = IrmStatus.DEPRECATED;

        emit IrmDeprecated(irmId);
    }

    /// @notice Undeprecates an IRM so it can be assigned to accounts again.
    /// @dev    Inserting at `priority` places `irm` at that priority and shifts the existing active IRMs at `priority`
    ///         and below one position to the right.
    /// @param  irmId    IRM address to undeprecate.
    /// @param  priority Priority where the IRM should be inserted.
    function undeprecateIrm(address irmId, uint8 priority) external onlyRole(IRM_UPDATER_ROLE) {
        _requireIrmSupported(irmId);
        if (_irmData[irmId].status != IrmStatus.DEPRECATED) revert IrmNotDeprecated(irmId);
        if (priority > _activeIrmIds.length) revert InvalidIrmPriority(priority);
        if (_activeIrmIds.length >= MAX_ACTIVE_IRMS) revert MaxActiveIrmsReached();

        _activeIrmIds.insertAt(irmId, priority);
        _irmData[irmId].status = IrmStatus.ACTIVE;

        emit IrmUndeprecated(irmId, priority);
    }

    /// @notice Removes an IRM which holds no debt, so it is no longer accounted for.
    /// @dev    Active and deprecated IRMs can both be removed. An IRM holding no debt has no accounts assigned to it,
    ///         so removing it leaves none pointing at a removed IRM. Re-adding `irmId` later starts it again from a
    ///         fresh borrow index.
    /// @param  irmId IRM address to remove.
    function removeIrm(address irmId) external onlyRole(IRM_UPDATER_ROLE) {
        _requireIrmSupported(irmId);
        if (_irmData[irmId].totalScaledDebt != 0) revert IrmHasDebt(irmId);

        (bool isActive, uint256 activeIndex) = _activeIrmIds.indexOf(irmId);
        if (isActive) _activeIrmIds.removeAt(activeIndex);

        (, uint256 supportedIndex) = _supportedIrmIds.indexOf(irmId);
        _supportedIrmIds.removeAt(supportedIndex);
        //@audit i need to check -> when i delte some thing from mapping it will became 0 instead of being a vacant space.
        delete _irmData[irmId];

        emit IrmRemoved(irmId);
    }

    /// @notice Reorders all active IRMs in a single call.
    /// @dev    `newActiveIrmIds` must include each active IRM exactly once. Deprecated IRMs are not affected.
    /// @param  newActiveIrmIds Active IRM ids ordered by priority.
    function setIrmPriorities(address[] calldata newActiveIrmIds) external onlyRole(IRM_UPDATER_ROLE) {
        uint256 length = _activeIrmIds.length;
        if (newActiveIrmIds.length != length) revert InvalidIrmPrioritiesLength(newActiveIrmIds.length, length);

        for (uint256 i; i < length; i++) {
            address irmId = newActiveIrmIds[i];
            if (_irmData[irmId].status != IrmStatus.ACTIVE) revert IrmNotActive(irmId);

            for (uint256 j = i + 1; j < length; j++) {
                if (irmId == newActiveIrmIds[j]) revert DuplicateIrm(irmId);
            }

            _activeIrmIds[i] = irmId;
        }

        emit IrmPrioritiesUpdated(newActiveIrmIds);
    }

    /// @notice Returns the timestamp when borrow indexes were last updated.
    /// @return Timestamp of the last borrow index update.
    function lastUpdateTs() external view returns (uint256) {
        return _lastUpdateTs;
    }

    /// @inheritdoc IDebtToken
    /// @dev    Sums the interest and retention each supported IRM has accrued since `_lastUpdateTs`. Returns early once
    ///         indexes are fresh: no IRM can have accrued over a zero-length period.
    function pendingInterest() external view override(IDebtToken) returns (uint256 accrued, uint256 retained) {
        // Exact equality checks same-block synchronization, regardless of the timestamp chosen.
        // forge-lint: disable-next-line(block-timestamp)
        if (_lastUpdateTs == block.timestamp) return (0, 0);

        for (uint256 i; i < _supportedIrmIds.length; i++) {
            (uint256 irmAccrued, uint256 irmRetained) = _pendingIrmInterest(_supportedIrmIds[i]);
            accrued += irmAccrued;
            retained += irmRetained;
        }
    }

    /// @inheritdoc IDebtToken
    /// @dev    Sums what each supported IRM's debt generates at its stored rates, so deprecated IRMs contribute for as
    ///         long as they carry debt.
    function annualInterest() external view override(IDebtToken) returns (uint256 interest, uint256 retained) {
        for (uint256 i; i < _supportedIrmIds.length; i++) {
            address irmId = _supportedIrmIds[i];
            IrmData storage irmData = _irmData[irmId];

            uint256 irmInterest = InterestMath.calcAnnualInterest(updatedTotalDebt(irmId), irmData.borrowRate);
            interest += irmInterest;
            retained += InterestMath.calcRetained(irmInterest, irmData.retentionRate);
        }
    }

    /// @notice Returns all active IRM ids ordered by priority.
    /// @return activeIrmIds Active IRM ids.
    function getActiveIrmIds() external view returns (address[] memory activeIrmIds) {
        return _activeIrmIds;
    }

    /// @notice Returns all deprecated IRM ids.
    /// @dev    Filtered out of the supported IRM ids, so these are ordered by when each IRM was added, not by when it
    ///         was deprecated.
    /// @return deprecatedIrmIds Deprecated IRM ids.
    function getDeprecatedIrmIds() external view returns (address[] memory deprecatedIrmIds) {
        uint256 length = _supportedIrmIds.length;

        /// @dev Every supported IRM is either active or deprecated, so the active ones account for the whole remainder.
        deprecatedIrmIds = new address[](length - _activeIrmIds.length);

        uint256 count;
        for (uint256 i; i < length; i++) {
            address irmId = _supportedIrmIds[i];
            if (_irmData[irmId].status == IrmStatus.DEPRECATED) deprecatedIrmIds[count++] = irmId;
        }
    }

    /// @notice Returns all supported IRM ids, active and deprecated, in the order they were added.
    /// @return supportedIrmIds Supported IRM ids.
    function getSupportedIrmIds() external view returns (address[] memory supportedIrmIds) {
        return _supportedIrmIds;
    }

    /// @notice Returns accounting data for an IRM.
    /// @param  irmId IRM address.
    /// @return Accounting data for `irmId`.
    function getIrmData(address irmId) external view returns (IrmData memory) {
        return _irmData[irmId];
    }

    /// @notice Returns the IRM an account is currently assigned to.
    /// @dev    Zero if the account holds no debt.
    /// @param  account Account to query.
    /// @return IRM address `account` is assigned to.
    function accountIrmId(address account) external view returns (address) {
        return _accountIrmId[account];
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "MultiInterestDebtToken";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @notice Returns whether an IRM is supported, i.e. active or deprecated.
    /// @param  irmId IRM address.
    /// @return True if `irmId` is supported.
    function isIrmSupported(address irmId) public view returns (bool) {
        return _irmData[irmId].status != IrmStatus.NONE;
    }

    /// @notice Returns the highest-priority active IRM applicable to an account.
    /// @dev    Reverts with `NoApplicableIrmFound` if no active IRM applies to `account`.
    /// @param  account Account to resolve an IRM for.
    /// @return IRM address applicable to `account`.
    function findIrmForAccount(address account) public view returns (address) {
        (bool found, address irmId) = _tryFindIrmForAccount(account);
        if (found) return irmId;
        revert NoApplicableIrmFound();
    }

    /// @notice Returns an account's debt balance including interest accrued to the current block.
    /// @param  account Account to query.
    /// @return Current debt balance of `account`.
    function balanceOf(address account) public view override(IERC20, ERC20Upgradeable) returns (uint256) {
        /// @dev An account holding no debt has no IRM assigned, so has no borrow index to state it at.
        uint256 scaledBalance = scaledBalanceOf(account);
        if (scaledBalance == 0) return 0;

        /// @dev State the account's scaled debt at the IRM's current borrow index to reflect interest accrued.
        return InterestMath.toActualDebt(scaledBalance, updatedBorrowIndex(_accountIrmId[account]));
    }

    /// @notice Returns an account's scaled debt, i.e. its debt normalised by the borrow index of its assigned IRM.
    /// @dev    Unlike `balanceOf` this does not grow as interest accrues; it only changes when debt is minted, burned
    ///         or moved to another IRM.
    /// @param  account Account to query.
    /// @return Scaled debt of `account`.
    function scaledBalanceOf(address account) public view returns (uint256) {
        return ERC20Upgradeable.balanceOf(account);
    }

    /// @notice Returns the total outstanding debt across all IRMs including interest accrued to the current block.
    /// @return totalDebt Current total debt.
    function totalSupply() public view override(IERC20, ERC20Upgradeable) returns (uint256 totalDebt) {
        for (uint256 i; i < _supportedIrmIds.length; i++) {
            totalDebt += updatedTotalDebt(_supportedIrmIds[i]);
        }
    }

    /// @notice Returns an IRM's borrow index including interest accrued to the current block.
    /// @param  irmId IRM address.
    /// @return Current borrow index.
    function updatedBorrowIndex(address irmId) public view returns (uint256) {
        _requireIrmSupported(irmId);
        IrmData storage irmData = _irmData[irmId];
        return
            InterestMath.calcBorrowIndex(irmData.storedBorrowIndex, irmData.borrowRate, block.timestamp - _lastUpdateTs);
    }

    /// @notice Returns an IRM's total outstanding debt including interest accrued to the current block.
    /// @param  irmId IRM address.
    /// @return Current total debt.
    function updatedTotalDebt(address irmId) public view returns (uint256) {
        _requireIrmSupported(irmId);
        return InterestMath.toActualDebt(_irmData[irmId].totalScaledDebt, updatedBorrowIndex(irmId));
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(DebtToken, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return DebtToken.supportsInterface(interfaceId)
            || AccessControlEnumerableUpgradeable.supportsInterface(interfaceId);
    }

    function _addIrm(address irmId, uint8 priority) internal {
        if (!ERC165Checker.supportsInterface(irmId, type(IIRM).interfaceId)) revert InvalidIrm(irmId);
        if (isIrmSupported(irmId)) revert IrmAlreadyAdded(irmId);
        if (priority > _activeIrmIds.length) revert InvalidIrmPriority(priority);
        if (_activeIrmIds.length >= MAX_ACTIVE_IRMS) revert MaxActiveIrmsReached();
        if (_supportedIrmIds.length >= MAX_SUPPORTED_IRMS) revert MaxSupportedIrmsReached();

        _irmData[irmId] = IrmData({
            status: IrmStatus.ACTIVE,
            storedBorrowIndex: MathUtils.ONE_18_DP,
            borrowRate: 0,
            retentionRate: 0,
            totalScaledDebt: 0
        });
        _activeIrmIds.insertAt(irmId, priority);
        _supportedIrmIds.push(irmId);

        emit IrmAdded(irmId, priority);
    }

    /// @dev Moves `account`'s debt into the highest-priority active IRM applicable to it. An account holding no debt
    ///      has no IRM assigned, so is left untouched.
    function _syncAccount(address account) internal override(DebtToken) {
        /// @dev Debt may only be moved between IRMs once interest has been accrued up to the current block; a stale
        /// index restates it without the elapsed interest, repricing that period at the new IRM's rate.
        _requireBorrowIndexesUpdated();

        /// @dev There is nothing to sync for an account with no debt.
        uint256 scaledBalance = scaledBalanceOf(account);
        if (scaledBalance == 0) return;

        /// @dev An account keeps its current IRM when no active IRM applies to it, and has nothing to move when the
        /// applicable IRM is the one it is already assigned to.
        address currentIrmId = _accountIrmId[account];
        (bool found, address newIrmId) = _tryFindIrmForAccount(account);
        //@audit If no active IRM applies (!found), or newIrmId == currentIrmId, it returns early without changing anything. This means an account on a DEPRECATED IRM stays on it indefinitely if no active IRM accepts it.
        if (!found || newIrmId == currentIrmId) return;

        /// @dev We have a new IRM so we need to restate the account's debt against the new IRM's borrow index and move
        /// it between the two buckets. Both buckets move by exactly the scaled amount the account gives up or takes on.
        uint256 debt = InterestMath.toActualDebt(scaledBalance, _irmData[currentIrmId].storedBorrowIndex);
        uint256 newScaledBalance = InterestMath.toScaledDebt(debt, _irmData[newIrmId].storedBorrowIndex);

        _burnScaledDebt(currentIrmId, account, scaledBalance);
        _mintScaledDebt(newIrmId, account, newScaledBalance);

        _accountIrmId[account] = newIrmId;

        emit AccountIrmAssigned(account, currentIrmId, newIrmId);
    }

// @audit Assumption (L496-L497): Assumes no external IRM calls back into the pool during borrowRate(), as a nested pool operation would recompute rates and the outer loop would overwrite them with stale state.
    function _accrueInterest() internal override(DebtToken) returns (uint256 accrued, uint256 retained) {
        for (uint256 i; i < _supportedIrmIds.length; i++) {
            (uint256 irmAccrued, uint256 irmRetained) = _updateIrmBorrowIndex(_supportedIrmIds[i]);
            accrued += irmAccrued;
            retained += irmRetained;
        }
        _lastUpdateTs = block.timestamp;
    }

    function _updateBorrowRates(uint256 idleLiquidity) internal override(DebtToken) {
        /// @dev Rates may only be recomputed once interest has been accrued up to the current block; otherwise a new
        /// rate would be applied retroactively over the elapsed period on the next borrow index update.
        _requireBorrowIndexesUpdated();

        uint256 totalDebt = totalSupply();

        /// @dev Assumes no IRM or borrow rate module calls back into the pool. A nested pool operation recomputes every
        /// rate, then this loop overwrites the current IRM and those after it with rates computed from the pool state read before it.
        for (uint256 i; i < _supportedIrmIds.length; i++) {
            _updateIrmBorrowRate(_supportedIrmIds[i], idleLiquidity, totalDebt);
        }
    }

    function _mintDebt(address account, uint256 amount) internal override(DebtToken) {
        /// @dev Debt may only be created once interest has been accrued up to the current block; a stale index
        /// overstates the scaled amount, charging the account the elapsed interest.
        _requireBorrowIndexesUpdated();

        /// @dev An account holding no debt has no IRM assigned, so is first assigned one to hold the new debt.
        address irmId;
        if (scaledBalanceOf(account) == 0) {
            irmId = findIrmForAccount(account);

            _accountIrmId[account] = irmId;
            emit AccountIrmAssigned(account, address(0), irmId);
        } else {
            irmId = _accountIrmId[account];
        }

        uint256 scaledAmount = InterestMath.toScaledDebt(amount, _irmData[irmId].storedBorrowIndex);

        _mintScaledDebt(irmId, account, scaledAmount);

        /// @dev The account's IRM is re-evaluated on every change to its debt, rather than relying on the caller to
        /// sync it.
        _syncAccount(account);
    }

    /// @dev Reverts when `amount` exceeds the account's debt: on the IRM's total if the account holds all of it,
    /// through `ERC20._burn` otherwise.
    function _burnDebt(address account, uint256 amount) internal override(DebtToken) {
        /// @dev Debt may only be retired once interest has been accrued up to the current block; a stale index
        /// overstates the scaled amount, crediting the account the elapsed interest.
        _requireBorrowIndexesUpdated();

        /// @dev Check IRM is supported so an unassigned account reverts.
        address irmId = _accountIrmId[account];
        _requireIrmSupported(irmId);

        uint256 scaledAmount = InterestMath.toScaledRepayment(amount, _irmData[irmId].storedBorrowIndex);

        _burnScaledDebt(irmId, account, scaledAmount);

        /// @dev An account holding no debt has no IRM assigned. Otherwise its IRM is re-evaluated, as on every change
        /// to its debt, rather than relying on the caller to sync it.
        if (scaledBalanceOf(account) == 0) {
            delete _accountIrmId[account];
            emit AccountIrmAssigned(account, irmId, address(0));
        } else {
            _syncAccount(account);
        }
    }

    function _mintScaledDebt(address irmId, address account, uint256 scaledAmount) internal {
        _irmData[irmId].totalScaledDebt += scaledAmount;
        ERC20Upgradeable._mint(account, scaledAmount);
    }

    function _burnScaledDebt(address irmId, address account, uint256 scaledAmount) internal {
        _irmData[irmId].totalScaledDebt -= scaledAmount;
        ERC20Upgradeable._burn(account, scaledAmount);
    }

    function _updateIrmBorrowIndex(address irmId) internal returns (uint256 accrued, uint256 retained) {
        IrmData storage irmData = _irmData[irmId];
        uint256 prevBorrowIndex = irmData.storedBorrowIndex;

        uint256 newBorrowIndex =
            InterestMath.calcBorrowIndex(prevBorrowIndex, irmData.borrowRate, block.timestamp - _lastUpdateTs);
        accrued = InterestMath.calcAccruedInterest(irmData.totalScaledDebt, prevBorrowIndex, newBorrowIndex);
        retained = InterestMath.calcRetained(accrued, irmData.retentionRate);

        irmData.storedBorrowIndex = newBorrowIndex;
    }

    function _updateIrmBorrowRate(address irmId, uint256 idleLiquidity, uint256 totalDebt) private {
        IrmData storage irmData = _irmData[irmId];
        uint256 borrowIndex = irmData.storedBorrowIndex;
        uint256 irmDebt = InterestMath.toActualDebt(irmData.totalScaledDebt, borrowIndex);

        uint256 borrowRate = IIRM(irmId).borrowRate(idleLiquidity, totalDebt, irmDebt);
        uint256 retentionRate = IIRM(irmId).retentionRate(idleLiquidity, totalDebt, irmDebt);
        irmData.borrowRate = borrowRate;
        irmData.retentionRate = retentionRate;

        emit IrmRatesUpdated(irmId, borrowIndex, borrowRate, retentionRate);
    }

    function _tryFindIrmForAccount(address account) private view returns (bool found, address irmId) {
        for (uint256 i; i < _activeIrmIds.length; i++) {
            address activeIrmId = _activeIrmIds[i];
            if (IIRM(activeIrmId).isApplicable(account)) return (true, activeIrmId);
        }
    }

    function _pendingIrmInterest(address irmId) private view returns (uint256 accrued, uint256 retained) {
        IrmData storage irmData = _irmData[irmId];
        accrued = InterestMath.calcAccruedInterest(
            irmData.totalScaledDebt, irmData.storedBorrowIndex, updatedBorrowIndex(irmId)
        );
        retained = InterestMath.calcRetained(accrued, irmData.retentionRate);
    }

    function _requireIrmSupported(address irmId) private view {
        if (!isIrmSupported(irmId)) revert IrmNotSupported(irmId);
    }

    function _requireBorrowIndexesUpdated() private view {
        // Exact equality checks same-block synchronization, regardless of the timestamp chosen.
        // forge-lint: disable-next-line(block-timestamp)
        if (_lastUpdateTs != block.timestamp) revert BorrowIndexesStale();
    }
}
```

### src/pool/irm/abstract/CappedIRM.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IIRM} from "../interfaces/IIRM.sol";
import {IRMConstants} from "../libraries/IRMConstants.sol";

/// @title Capped Interest Rate Model
/// @notice Reusable base that caps the borrow rate returned by an IRM at 1,000% and the retention rate at 100%.
/// @dev Applies the caps after the concrete implementation calculates each rate. Concrete `IIRM` implementations should
///      inherit this contract or enforce equivalent bounds themselves.
abstract contract CappedIRM is IIRM {
    /// @inheritdoc IIRM
    function borrowRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        external
        override
        returns (uint256)
    {
        return Math.min(_borrowRate(idleLiquidity, totalDebt, totalIrmDebt), IRMConstants.MAX_BORROW_RATE);
    }

    /// @inheritdoc IIRM
    function previewBorrowRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        external
        view
        override
        returns (uint256)
    {
        return Math.min(_previewBorrowRate(idleLiquidity, totalDebt, totalIrmDebt), IRMConstants.MAX_BORROW_RATE);
    }

    /// @inheritdoc IIRM
    function retentionRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        external
        view
        override
        returns (uint256)
    {
        return Math.min(_retentionRate(idleLiquidity, totalDebt, totalIrmDebt), IRMConstants.MAX_RETENTION_RATE);
    }

    /// @notice Calculates the borrow rate before applying the 1,000% cap, updating any state the IRM keeps.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @param totalIrmDebt Current total debt using this IRM.
    /// @return Uncapped borrow rate, scaled to 18dp.
    function _borrowRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        virtual
        returns (uint256);

    /// @notice Calculates the borrow rate `_borrowRate` would return before applying the 1,000% cap, without updating
    ///         state.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @param totalIrmDebt Current total debt using this IRM.
    /// @return Uncapped borrow rate, scaled to 18dp.
    function _previewBorrowRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        view
        virtual
        returns (uint256);

    /// @notice Calculates the retention rate before applying the 100% cap.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @param totalIrmDebt Current total debt using this IRM.
    /// @return Uncapped retention rate, scaled to 18dp.
    function _retentionRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        view
        virtual
        returns (uint256);
}
```

### src/pool/irm/ComposedIRM.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IVersioned} from "../../interfaces/IVersioned.sol";
import {IIRM} from "./interfaces/IIRM.sol";
import {CappedIRM} from "./abstract/CappedIRM.sol";
import {AlwaysApplicableCondition} from "./libraries/condition/AlwaysApplicableCondition.sol";
import {DoublePiecewiseLinearBorrowRate} from "./libraries/borrow-rate/DoublePiecewiseLinearBorrowRate.sol";
import {ExternalBorrowRate} from "./libraries/borrow-rate/ExternalBorrowRate.sol";
import {ExternalCondition} from "./libraries/condition/ExternalCondition.sol";
import {ExternalRetentionRate} from "./libraries/retention-rate/ExternalRetentionRate.sol";
import {FixedBorrowRate} from "./libraries/borrow-rate/FixedBorrowRate.sol";
import {FixedRetentionRate} from "./libraries/retention-rate/FixedRetentionRate.sol";
import {LinearBorrowRate} from "./libraries/borrow-rate/LinearBorrowRate.sol";
import {PiecewiseLinearBorrowRate} from "./libraries/borrow-rate/PiecewiseLinearBorrowRate.sol";
import {PowerBorrowRate} from "./libraries/borrow-rate/PowerBorrowRate.sol";
import {TokenBalanceCondition} from "./libraries/condition/TokenBalanceCondition.sol";
import {YieldTrackingBorrowRate} from "./libraries/borrow-rate/YieldTrackingBorrowRate.sol";

/// @title Composed Interest Rate Model
/// @notice Composes borrow rate, retention rate, and applicability condition modules into one IRM.
/// @dev    Inherits `CappedIRM`, so rates from every built-in or external module are capped before being returned to
///         consumers. Only the borrow rate caller set at initialisation can call `borrowRate`, since an external module
///         may update its state on that call. Module dispatch falls through to `EXTERNAL` without checking for it,
///         since ABI decoding rejects out-of-range enum values and every stored type has passed validation.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract ComposedIRM is CappedIRM, AccessControlEnumerableUpgradeable {
    /// @notice Supported borrow rate module types.
    enum BorrowRateType {
        FIXED,
        LINEAR,
        PIECEWISE_LINEAR,
        DOUBLE_PIECEWISE_LINEAR,
        POWER,
        YIELD_TRACKING,
        EXTERNAL
    }

    /// @notice Supported retention rate module types.
    enum RetentionRateType {
        FIXED,
        EXTERNAL
    }

    /// @notice Supported condition module types.
    enum ConditionType {
        ALWAYS_APPLICABLE,
        TOKEN_BALANCE,
        EXTERNAL
    }

    /// @notice Role allowed to update borrow rate configuration.
    bytes32 public constant BORROW_RATE_UPDATER_ROLE = keccak256("BORROW_RATE_UPDATER_ROLE");
    /// @notice Role allowed to update retention rate configuration.
    bytes32 public constant RETENTION_RATE_UPDATER_ROLE = keccak256("RETENTION_RATE_UPDATER_ROLE");
    /// @notice Role allowed to update condition configuration.
    bytes32 public constant CONDITION_UPDATER_ROLE = keccak256("CONDITION_UPDATER_ROLE");

    /// @notice Only account allowed to call `borrowRate`.
    address private _borrowRateCaller;

    /// @notice Current borrow rate module type.
    BorrowRateType private _borrowRateType;
    /// @notice Current retention rate module type.
    RetentionRateType private _retentionRateType;
    /// @notice Current condition module type.
    ConditionType private _conditionType;

    /// @notice Encoded parameters for the current borrow rate module.
    bytes private _borrowRateParams;
    /// @notice Encoded parameters for the current retention rate module.
    bytes private _retentionRateParams;
    /// @notice Encoded parameters for the current condition module.
    bytes private _conditionParams;

    /// @notice Emitted when the borrow rate module type and parameters are updated.
    /// @param oldBorrowRateType Previous borrow rate module type.
    /// @param oldParams Previous encoded borrow rate parameters.
    /// @param newBorrowRateType New borrow rate module type.
    /// @param newParams New encoded borrow rate parameters.
    event BorrowRateUpdated(
        BorrowRateType indexed oldBorrowRateType,
        bytes oldParams,
        BorrowRateType indexed newBorrowRateType,
        bytes newParams
    );
    /// @notice Emitted when the retention rate module type and parameters are updated.
    /// @param oldRetentionRateType Previous retention rate module type.
    /// @param oldParams Previous encoded retention rate parameters.
    /// @param newRetentionRateType New retention rate module type.
    /// @param newParams New encoded retention rate parameters.
    event RetentionRateUpdated(
        RetentionRateType indexed oldRetentionRateType,
        bytes oldParams,
        RetentionRateType indexed newRetentionRateType,
        bytes newParams
    );
    /// @notice Emitted when the condition module type and parameters are updated.
    /// @param oldConditionType Previous condition module type.
    /// @param oldParams Previous encoded condition parameters.
    /// @param newConditionType New condition module type.
    /// @param newParams New encoded condition parameters.
    event ConditionUpdated(
        ConditionType indexed oldConditionType, bytes oldParams, ConditionType indexed newConditionType, bytes newParams
    );

    /// @notice Reverts when borrow rate parameters are invalid for a module type.
    /// @param borrowRateType Borrow rate module type being validated.
    /// @param params Encoded borrow rate parameters.
    error InvalidBorrowRateParams(BorrowRateType borrowRateType, bytes params);
    /// @notice Reverts when retention rate parameters are invalid for a module type.
    /// @param retentionRateType Retention rate module type being validated.
    /// @param params Encoded retention rate parameters.
    error InvalidRetentionRateParams(RetentionRateType retentionRateType, bytes params);
    /// @notice Reverts when condition parameters are invalid for a module type.
    /// @param conditionType Condition module type being validated.
    /// @param params Encoded condition parameters.
    error InvalidConditionParams(ConditionType conditionType, bytes params);
    /// @notice Reverts when `borrowRate` is called by an account other than the borrow rate caller.
    error NotBorrowRateCaller();

    /// @notice Restricts a function to the borrow rate caller.
    modifier onlyBorrowRateCaller() {
        if (msg.sender != _borrowRateCaller) revert NotBorrowRateCaller();
        _;
    }

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with its borrow rate caller, module types, parameters, and role members.
    /// @dev Callable once per clone.
    /// @param borrowRateCaller_ Only account allowed to call `borrowRate`.
    /// @param borrowRateType_ Initial borrow rate module type.
    /// @param borrowRateParams_ Initial encoded borrow rate parameters.
    /// @param retentionRateType_ Initial retention rate module type.
    /// @param retentionRateParams_ Initial encoded retention rate parameters.
    /// @param conditionType_ Initial condition module type.
    /// @param conditionParams_ Initial encoded condition parameters.
    /// @param defaultAdmin Initial default admin role member.
    /// @param borrowRateUpdater Initial borrow rate updater role member.
    /// @param retentionRateUpdater Initial retention rate updater role member.
    /// @param conditionUpdater Initial condition updater role member.
    function initialize(
        address borrowRateCaller_,
        BorrowRateType borrowRateType_,
        bytes calldata borrowRateParams_,
        RetentionRateType retentionRateType_,
        bytes calldata retentionRateParams_,
        ConditionType conditionType_,
        bytes calldata conditionParams_,
        address defaultAdmin,
        address borrowRateUpdater,
        address retentionRateUpdater,
        address conditionUpdater
    ) external initializer {
        __AccessControlEnumerable_init();

        _borrowRateCaller = borrowRateCaller_;

        _setBorrowRate(borrowRateType_, borrowRateParams_);
        _setRetentionRate(retentionRateType_, retentionRateParams_);
        _setCondition(conditionType_, conditionParams_);

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        if (borrowRateUpdater != address(0)) _grantRole(BORROW_RATE_UPDATER_ROLE, borrowRateUpdater);
        if (retentionRateUpdater != address(0)) _grantRole(RETENTION_RATE_UPDATER_ROLE, retentionRateUpdater);
        if (conditionUpdater != address(0)) _grantRole(CONDITION_UPDATER_ROLE, conditionUpdater);
    }

    /// @notice Updates the borrow rate module type and parameters.
    /// @dev `newParams` must be valid for `newType`.
    /// @param newType New borrow rate module type.
    /// @param newParams New encoded borrow rate parameters.
    function setBorrowRate(BorrowRateType newType, bytes calldata newParams)
        external
        onlyRole(BORROW_RATE_UPDATER_ROLE)
    {
        _setBorrowRate(newType, newParams);
    }

    /// @notice Updates the retention rate module type and parameters.
    /// @dev `newParams` must be valid for `newType`.
    /// @param newType New retention rate module type.
    /// @param newParams New encoded retention rate parameters.
    function setRetentionRate(RetentionRateType newType, bytes calldata newParams)
        external
        onlyRole(RETENTION_RATE_UPDATER_ROLE)
    {
        _setRetentionRate(newType, newParams);
    }

    /// @notice Updates the condition module type and parameters.
    /// @dev `newParams` must be valid for `newType`.
    /// @param newType New condition module type.
    /// @param newParams New encoded condition parameters.
    function setCondition(ConditionType newType, bytes calldata newParams) external onlyRole(CONDITION_UPDATER_ROLE) {
        _setCondition(newType, newParams);
    }

    /// @inheritdoc IIRM
    function isApplicable(address account) external view override returns (bool) {
        return _isApplicable(account);
    }

    /// @notice Returns the only account allowed to call `borrowRate`.
    /// @return Borrow rate caller.
    function borrowRateCaller() external view returns (address) {
        return _borrowRateCaller;
    }

    /// @notice Returns the current borrow rate module type and parameters.
    /// @return type_ Current borrow rate module type.
    /// @return params Encoded parameters for the current borrow rate module.
    function borrowRateConfig() external view returns (BorrowRateType type_, bytes memory params) {
        return (_borrowRateType, _borrowRateParams);
    }

    /// @notice Returns the current retention rate module type and parameters.
    /// @return type_ Current retention rate module type.
    /// @return params Encoded parameters for the current retention rate module.
    function retentionRateConfig() external view returns (RetentionRateType type_, bytes memory params) {
        return (_retentionRateType, _retentionRateParams);
    }

    /// @notice Returns the current condition module type and parameters.
    /// @return type_ Current condition module type.
    /// @return params Encoded parameters for the current condition module.
    function conditionConfig() external view returns (ConditionType type_, bytes memory params) {
        return (_conditionType, _conditionParams);
    }

    /// @inheritdoc IVersioned
    function contractName() external pure returns (string memory name_) {
        return "ComposedIRM";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure returns (string memory version_) {
        return "1.0.0";
    }

    /// @notice Returns whether this contract supports an interface.
    /// @param interfaceId Interface identifier.
    /// @return True if `interfaceId` is supported.
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(IIRM).interfaceId || interfaceId == type(IVersioned).interfaceId
            || super.supportsInterface(interfaceId);
    }

    function _setBorrowRate(BorrowRateType newType, bytes memory newParams) internal {
        if (!_isValidBorrowRateParams(newType, newParams)) revert InvalidBorrowRateParams(newType, newParams);

        BorrowRateType oldType = _borrowRateType;
        bytes memory oldParams = _borrowRateParams;
        _borrowRateType = newType;
        _borrowRateParams = newParams;

        emit BorrowRateUpdated(oldType, oldParams, newType, newParams);
    }

    function _setRetentionRate(RetentionRateType newType, bytes memory newParams) internal {
        if (!_isValidRetentionRateParams(newType, newParams)) revert InvalidRetentionRateParams(newType, newParams);

        RetentionRateType oldType = _retentionRateType;
        bytes memory oldParams = _retentionRateParams;
        _retentionRateType = newType;
        _retentionRateParams = newParams;

        emit RetentionRateUpdated(oldType, oldParams, newType, newParams);
    }

    function _setCondition(ConditionType newType, bytes memory newParams) internal {
        if (!_isValidConditionParams(newType, newParams)) revert InvalidConditionParams(newType, newParams);

        ConditionType oldType = _conditionType;
        bytes memory oldParams = _conditionParams;
        _conditionType = newType;
        _conditionParams = newParams;

        emit ConditionUpdated(oldType, oldParams, newType, newParams);
    }

    function _borrowRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        override
        onlyBorrowRateCaller
        returns (uint256)
    {
        /// @dev Only an external module can keep state, so every other type returns its preview.
        if (_borrowRateType == BorrowRateType.EXTERNAL) {
            return ExternalBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        return _previewBorrowRate(idleLiquidity, totalDebt, totalIrmDebt);
    }

    function _previewBorrowRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        view
        override
        returns (uint256)
    {
        if (_borrowRateType == BorrowRateType.FIXED) {
            return FixedBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        if (_borrowRateType == BorrowRateType.LINEAR) {
            return LinearBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        if (_borrowRateType == BorrowRateType.PIECEWISE_LINEAR) {
            return PiecewiseLinearBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        if (_borrowRateType == BorrowRateType.DOUBLE_PIECEWISE_LINEAR) {
            return DoublePiecewiseLinearBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        if (_borrowRateType == BorrowRateType.POWER) {
            return PowerBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        if (_borrowRateType == BorrowRateType.YIELD_TRACKING) {
            return YieldTrackingBorrowRate.borrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        return ExternalBorrowRate.previewBorrowRate(_borrowRateParams, idleLiquidity, totalDebt, totalIrmDebt);
    }

    function _retentionRate(uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        view
        override
        returns (uint256)
    {
        if (_retentionRateType == RetentionRateType.FIXED) {
            return FixedRetentionRate.retentionRate(_retentionRateParams, idleLiquidity, totalDebt, totalIrmDebt);
        }
        return ExternalRetentionRate.retentionRate(_retentionRateParams, idleLiquidity, totalDebt, totalIrmDebt);
    }

    function _isValidBorrowRateParams(BorrowRateType type_, bytes memory params) private view returns (bool) {
        if (type_ == BorrowRateType.FIXED) return FixedBorrowRate.isValid(params);
        if (type_ == BorrowRateType.LINEAR) return LinearBorrowRate.isValid(params);
        if (type_ == BorrowRateType.PIECEWISE_LINEAR) return PiecewiseLinearBorrowRate.isValid(params);
        if (type_ == BorrowRateType.DOUBLE_PIECEWISE_LINEAR) return DoublePiecewiseLinearBorrowRate.isValid(params);
        if (type_ == BorrowRateType.POWER) return PowerBorrowRate.isValid(params);
        if (type_ == BorrowRateType.YIELD_TRACKING) return YieldTrackingBorrowRate.isValid(params);
        return ExternalBorrowRate.isValid(params);
    }

    function _isValidRetentionRateParams(RetentionRateType type_, bytes memory params) private view returns (bool) {
        if (type_ == RetentionRateType.FIXED) return FixedRetentionRate.isValid(params);
        return ExternalRetentionRate.isValid(params);
    }

    function _isValidConditionParams(ConditionType type_, bytes memory params) private view returns (bool) {
        if (type_ == ConditionType.ALWAYS_APPLICABLE) return AlwaysApplicableCondition.isValid(params);
        if (type_ == ConditionType.TOKEN_BALANCE) return TokenBalanceCondition.isValid(params);
        return ExternalCondition.isValid(params);
    }

    function _isApplicable(address account) private view returns (bool) {
        if (_conditionType == ConditionType.ALWAYS_APPLICABLE) {
            return AlwaysApplicableCondition.isApplicable(_conditionParams, account);
        }
        if (_conditionType == ConditionType.TOKEN_BALANCE) {
            return TokenBalanceCondition.isApplicable(_conditionParams, account);
        }
        return ExternalCondition.isApplicable(_conditionParams, account);
    }
}
```

### src/pool/irm/libraries/borrow-rate/DoublePiecewiseLinearBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MathUtils} from "../../../../lib/MathUtils.sol";
import {InterestMath} from "../../../lib/InterestMath.sol";
import {IRMConstants} from "../IRMConstants.sol";

/// @title Double Piecewise Linear Borrow Rate Library
/// @notice Computes a borrow rate from pool utilisation using three linear slopes separated by two utilisation points.
library DoublePiecewiseLinearBorrowRate {
    /// @notice Validates double piecewise linear borrow rate parameters.
    /// @dev `params` must be `abi.encode(uint256 baseRate, uint256 utilisation1, uint256 utilisation2, uint256 slope1,
    ///      uint256 slope2, uint256 slope3)`. Reverts from arithmetic overflow are propagated.
    /// @param params Encoded base rate, utilisation points, and slopes, all scaled to 18dp.
    /// @return True if the utilisation points and maximum configured borrow rate are within the supported ranges.
    function isValid(bytes memory params) internal pure returns (bool) {
        if (params.length != 192) return false;

        (uint256 baseRate, uint256 utilisation1, uint256 utilisation2, uint256 slope1, uint256 slope2, uint256 slope3) =
            abi.decode(params, (uint256, uint256, uint256, uint256, uint256, uint256));

        return utilisation1 > 0 && utilisation1 < utilisation2 && utilisation2 < MathUtils.ONE_18_DP
            && baseRate + slope1 + slope2 + slope3 <= IRMConstants.MAX_BORROW_RATE;
    }

    /// @notice Returns the double piecewise linear borrow rate for the current pool utilisation.
    /// @dev `params` must use the encoding documented in `isValid`. Total IRM debt is ignored because this model
    ///      depends only on pool utilisation.
    /// @param params Encoded base rate, utilisation points, and slopes, all scaled to 18dp.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @return Borrow rate, scaled to 18dp.
    function borrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        internal
        pure
        returns (uint256)
    {
        (uint256 baseRate, uint256 utilisation1, uint256 utilisation2, uint256 slope1, uint256 slope2, uint256 slope3) =
            abi.decode(params, (uint256, uint256, uint256, uint256, uint256, uint256));

        uint256 utilisation = InterestMath.calcUtilisation(idleLiquidity, totalDebt);

        if (utilisation <= utilisation1) {
            return baseRate + Math.mulDiv(utilisation, slope1, utilisation1);
        }

        if (utilisation <= utilisation2) {
            uint256 excessUtilisation = utilisation - utilisation1;
            uint256 excessUtilisationRange = utilisation2 - utilisation1;

            return baseRate + slope1 + Math.mulDiv(excessUtilisation, slope2, excessUtilisationRange);
        }

        uint256 finalExcessUtilisation = utilisation - utilisation2;
        uint256 finalExcessUtilisationRange = MathUtils.ONE_18_DP - utilisation2;

        return baseRate + slope1 + slope2 + Math.mulDiv(finalExcessUtilisation, slope3, finalExcessUtilisationRange);
    }
}
```

### src/pool/irm/libraries/borrow-rate/ExternalBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

import {IBorrowRateModule} from "../../interfaces/IBorrowRateModule.sol";

/// @title External Borrow Rate Library
/// @notice Delegates borrow rate validation and calculation to an external borrow rate module.
/// @dev Borrow rate parameters must be encoded as `abi.encode(address module, bytes externalModuleParams)`. The
///      external module is responsible for validating and interpreting `externalModuleParams`.
library ExternalBorrowRate {
    /// @notice Validates an external borrow rate module and its parameters.
    /// @dev Reverts from ABI decoding or the external module are propagated.
    /// @param params Parameters encoded as `abi.encode(address module, bytes externalModuleParams)`.
    /// @return True if the module is supported and accepts its parameters.
    function isValid(bytes memory params) internal view returns (bool) {
        if (params.length < 96) return false;

        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        if (!ERC165Checker.supportsInterface(module, type(IBorrowRateModule).interfaceId)) return false;

        return IBorrowRateModule(module).isValid(externalModuleParams);
    }

    /// @notice Returns the borrow rate calculated by an external borrow rate module, updating any state the module
    ///         keeps.
    /// @dev `params` is assumed to have previously passed `isValid`. The module response is returned unchanged and is
    ///      capped by the calling IRM. Reverts from ABI decoding or the external module are propagated.
    /// @param params Encoded external borrow rate module address and module-specific parameters.
    /// @param idleLiquidity Current idle liquidity in the pool.
    /// @param totalDebt Current total debt in the pool.
    /// @param totalIrmDebt Current total debt using this IRM.
    /// @return Borrow rate returned by the external module, scaled to 18dp.
    function borrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        returns (uint256)
    {
        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        return IBorrowRateModule(module).borrowRate(externalModuleParams, idleLiquidity, totalDebt, totalIrmDebt);
    }

    /// @notice Returns the borrow rate `borrowRate` would return, without updating state.
    /// @dev `params` is assumed to have previously passed `isValid`. The module response is returned unchanged and is
    ///      capped by the calling IRM. Reverts from ABI decoding or the external module are propagated.
    /// @param params Encoded external borrow rate module address and module-specific parameters.
    /// @param idleLiquidity Current idle liquidity in the pool.
    /// @param totalDebt Current total debt in the pool.
    /// @param totalIrmDebt Current total debt using this IRM.
    /// @return Borrow rate previewed by the external module, scaled to 18dp.
    function previewBorrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        view
        returns (uint256)
    {
        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        return IBorrowRateModule(module).previewBorrowRate(externalModuleParams, idleLiquidity, totalDebt, totalIrmDebt);
    }
}
```

### src/pool/irm/libraries/borrow-rate/FixedBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IRMConstants} from "../IRMConstants.sol";

/// @title Fixed Borrow Rate Library
/// @notice Computes a borrow rate that is fixed by configuration.
library FixedBorrowRate {
    /// @notice Validates fixed borrow rate parameters.
    /// @dev `params` must be `abi.encode(uint256 borrowRate_)`.
    /// @param params Encoded fixed borrow rate, scaled to 18dp.
    /// @return True if the encoded borrow rate is within the supported range.
    function isValid(bytes memory params) internal pure returns (bool) {
        if (params.length != 32) return false;

        uint256 borrowRate_ = abi.decode(params, (uint256));
        return borrowRate_ <= IRMConstants.MAX_BORROW_RATE;
    }

    /// @notice Returns the configured fixed borrow rate.
    /// @dev Liquidity and debt inputs are ignored because the borrow rate is fixed.
    /// @param params Encoded fixed borrow rate, scaled to 18dp.
    /// @return Fixed borrow rate, scaled to 18dp.
    function borrowRate(bytes memory params, uint256, uint256, uint256) internal pure returns (uint256) {
        return abi.decode(params, (uint256));
    }
}
```

### src/pool/irm/libraries/borrow-rate/LinearBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MathUtils} from "../../../../lib/MathUtils.sol";
import {InterestMath} from "../../../lib/InterestMath.sol";
import {IRMConstants} from "../IRMConstants.sol";

/// @title Linear Borrow Rate Library
/// @notice Computes a borrow rate from pool utilisation using a single linear slope.
library LinearBorrowRate {
    /// @notice Validates linear borrow rate parameters.
    /// @dev `params` must be `abi.encode(uint256 baseRate, uint256 slope)`. Reverts from arithmetic overflow are
    ///      propagated.
    /// @param params Encoded base rate and slope, both scaled to 18dp.
    /// @return True if the maximum configured borrow rate is within the supported range.
    function isValid(bytes memory params) internal pure returns (bool) {
        if (params.length != 64) return false;

        (uint256 baseRate, uint256 slope) = abi.decode(params, (uint256, uint256));
        return baseRate + slope <= IRMConstants.MAX_BORROW_RATE;
    }

    /// @notice Returns the linear borrow rate for the current pool utilisation.
    /// @dev `params` must use the encoding documented in `isValid`. Total IRM debt is ignored because this model
    ///      depends only on pool utilisation.
    /// @param params Encoded base rate and slope, both scaled to 18dp.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @return Borrow rate, scaled to 18dp.
    function borrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        internal
        pure
        returns (uint256)
    {
        (uint256 baseRate, uint256 slope) = abi.decode(params, (uint256, uint256));

        uint256 utilisation = InterestMath.calcUtilisation(idleLiquidity, totalDebt);

        return baseRate + Math.mulDiv(utilisation, slope, MathUtils.ONE_18_DP);
    }
}
```

### src/pool/irm/libraries/borrow-rate/PiecewiseLinearBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MathUtils} from "../../../../lib/MathUtils.sol";
import {InterestMath} from "../../../lib/InterestMath.sol";
import {IRMConstants} from "../IRMConstants.sol";

/// @title Piecewise Linear Borrow Rate Library
/// @notice Computes a borrow rate from pool utilisation using two linear slopes separated by an optimal utilisation.
library PiecewiseLinearBorrowRate {
    /// @notice Validates piecewise linear borrow rate parameters.
    /// @dev `params` must be
    ///      `abi.encode(uint256 baseRate, uint256 optimalUtilisation, uint256 slope1, uint256 slope2)`. Reverts from
    ///      arithmetic overflow are propagated.
    /// @param params Encoded base rate, optimal utilisation, and slopes, all scaled to 18dp.
    /// @return True if the optimal utilisation and maximum configured borrow rate are within the supported ranges.
    function isValid(bytes memory params) internal pure returns (bool) {
        if (params.length != 128) return false;

        (uint256 baseRate, uint256 optimalUtilisation, uint256 slope1, uint256 slope2) =
            abi.decode(params, (uint256, uint256, uint256, uint256));

        return optimalUtilisation > 0 && optimalUtilisation < MathUtils.ONE_18_DP
            && baseRate + slope1 + slope2 <= IRMConstants.MAX_BORROW_RATE;
    }

    /// @notice Returns the piecewise linear borrow rate for the current pool utilisation.
    /// @dev `params` must use the encoding documented in `isValid`. Total IRM debt is ignored because this model
    ///      depends only on pool utilisation.
    /// @param params Encoded base rate, optimal utilisation, and slopes, all scaled to 18dp.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @return Borrow rate, scaled to 18dp.
    function borrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        internal
        pure
        returns (uint256)
    {
        (uint256 baseRate, uint256 optimalUtilisation, uint256 slope1, uint256 slope2) =
            abi.decode(params, (uint256, uint256, uint256, uint256));

        uint256 utilisation = InterestMath.calcUtilisation(idleLiquidity, totalDebt);

        if (utilisation <= optimalUtilisation) {
            return baseRate + Math.mulDiv(utilisation, slope1, optimalUtilisation);
        }

        uint256 excessUtilisation = utilisation - optimalUtilisation;
        uint256 excessUtilisationRange = MathUtils.ONE_18_DP - optimalUtilisation;

        return baseRate + slope1 + Math.mulDiv(excessUtilisation, slope2, excessUtilisationRange);
    }
}
```

### src/pool/irm/libraries/borrow-rate/PowerBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MathUtils} from "../../../../lib/MathUtils.sol";
import {InterestMath} from "../../../lib/InterestMath.sol";
import {IRMConstants} from "../IRMConstants.sol";

/// @title Power Borrow Rate Library
/// @notice Computes a borrow rate from pool utilisation using a configurable power curve.
/// @dev The curve is `baseRate + slope * utilisation ** exponent`, with rates and utilisation scaled to 18dp.
library PowerBorrowRate {
    /// @notice Maximum supported exponent for the utilisation power curve.
    /// @dev Capped at 10 to support strongly convex curves while avoiding excessively sharp configurations that
    ///      contribute little below high utilisation and increase computation.
    uint256 internal constant MAX_EXPONENT = 10;

    /// @notice Validates power borrow rate parameters.
    /// @dev `params` must be `abi.encode(uint256 baseRate, uint256 slope, uint256 exponent)`. Reverts from arithmetic
    ///      overflow are propagated.
    /// @param params Encoded base rate and slope, both scaled to 18dp, and an unscaled integer exponent.
    /// @return True if the exponent and maximum configured borrow rate are within the supported ranges.
    function isValid(bytes memory params) internal pure returns (bool) {
        if (params.length != 96) return false;

        (uint256 baseRate, uint256 slope, uint256 exponent) = abi.decode(params, (uint256, uint256, uint256));
        return exponent > 1 && exponent <= MAX_EXPONENT && baseRate + slope <= IRMConstants.MAX_BORROW_RATE;
    }

    /// @notice Returns the power borrow rate for the current pool utilisation.
    /// @dev `params` must use the encoding documented in `isValid`. Fixed-point operations round down, including
    ///      intermediate operations performed during exponentiation. Total IRM debt is ignored because this model
    ///      depends only on pool utilisation.
    /// @param params Encoded base rate and slope, both scaled to 18dp, and an unscaled integer exponent.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @return Borrow rate, scaled to 18dp.
    function borrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        internal
        pure
        returns (uint256)
    {
        (uint256 baseRate, uint256 slope, uint256 exponent) = abi.decode(params, (uint256, uint256, uint256));

        uint256 utilisation = InterestMath.calcUtilisation(idleLiquidity, totalDebt);
        uint256 poweredUtilisation = MathUtils.exponentialBySquaring(utilisation, exponent, MathUtils.ONE_18_DP);

        return baseRate + Math.mulDiv(slope, poweredUtilisation, MathUtils.ONE_18_DP);
    }
}
```

### src/pool/irm/libraries/borrow-rate/YieldTrackingBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {SignedMath} from "@openzeppelin/contracts/utils/math/SignedMath.sol";

import {MathUtils} from "../../../../lib/MathUtils.sol";
import {InterestMath} from "../../../lib/InterestMath.sol";
import {IYieldAdapter} from "../../interfaces/IYieldAdapter.sol";
import {IRMConstants} from "../IRMConstants.sol";

/// @title Yield Tracking Borrow Rate Library
/// @notice Computes a borrow rate that is flat at a target rate tracking an external yield up to an optimal
///         utilisation, then rises linearly to full utilisation.
/// @dev The target rate is the tracked APR, bounded to `[aprMin, aprMax]`, less `spread` and floored at zero. A
///      negative `spread` adds a premium instead, so the target rate can exceed `aprMax`. While the adapter reports no
///      APR, or one older than `staleAfter`, `fallbackTarget` is the target rate instead.
library YieldTrackingBorrowRate {
    /// @notice Yield tracking borrow rate parameters.
    /// @param adapter Adapter the tracked APR is read from.
    /// @param window Lookback window the tracked APR is measured over, in seconds.
    /// @param spread Amount subtracted from the bounded tracked APR to give the target rate, scaled to 18dp. Negative
    ///        to add a premium instead.
    /// @param aprMin Floor applied to the tracked APR before the spread, scaled to 18dp.
    /// @param aprMax Cap applied to the tracked APR before the spread, scaled to 18dp.
    /// @param staleAfter Maximum age of the tracked APR before the fallback target rate applies, in seconds.
    /// @param fallbackTarget Target rate while the tracked APR is stale, scaled to 18dp.
    /// @param optimalUtilisation Utilisation up to which the borrow rate equals the target rate, scaled to 18dp.
    /// @param slope Rise in borrow rate from optimal to full utilisation, scaled to 18dp.
    struct Params {
        IYieldAdapter adapter;
        uint256 window;
        int256 spread;
        uint256 aprMin;
        uint256 aprMax;
        uint256 staleAfter;
        uint256 fallbackTarget;
        uint256 optimalUtilisation;
        uint256 slope;
    }

    /// @notice Validates yield tracking borrow rate parameters.
    /// @dev `params` must be `abi.encode(Params)`. Reverts from ABI decoding, arithmetic overflow or the adapter are
    ///      propagated.
    /// @param params Encoded `Params`.
    /// @return True if the adapter supports the yield adapter interface and the window, the APR bounds are ordered, and
    ///         the optimal utilisation and maximum attainable borrow rate are within the supported ranges.
    function isValid(bytes memory params) internal view returns (bool) {
        if (params.length != 288) return false;

        Params memory p = abi.decode(params, (Params));

        if (p.aprMin > p.aprMax || p.optimalUtilisation == 0 || p.optimalUtilisation >= MathUtils.ONE_18_DP) {
            return false;
        }

        uint256 maxTargetRate = Math.max(_applySpread(p.aprMax, p.spread), p.fallbackTarget);
        if (maxTargetRate + p.slope > IRMConstants.MAX_BORROW_RATE) return false;

        if (!ERC165Checker.supportsInterface(address(p.adapter), type(IYieldAdapter).interfaceId)) return false;

        return p.adapter.isValidWindow(p.window);
    }

    /// @notice Returns the yield tracking borrow rate for the current pool utilisation.
    /// @dev `params` must use the encoding documented in `isValid`. Total IRM debt is ignored because this model
    ///      depends only on pool utilisation. Reverts from ABI decoding or the adapter are propagated.
    /// @param params Encoded `Params`.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @return Borrow rate, scaled to 18dp.
    function borrowRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        internal
        view
        returns (uint256)
    {
        Params memory p = abi.decode(params, (Params));

        uint256 targetRate = _targetRate(p);

        uint256 utilisation = InterestMath.calcUtilisation(idleLiquidity, totalDebt);
        if (utilisation <= p.optimalUtilisation) return targetRate;

        uint256 excessUtilisation = utilisation - p.optimalUtilisation;
        uint256 excessUtilisationRange = MathUtils.ONE_18_DP - p.optimalUtilisation;

        return targetRate + Math.mulDiv(excessUtilisation, p.slope, excessUtilisationRange);
    }

    /// @notice Returns the target rate for the flat region up to the optimal utilisation.
    /// @dev A zero `updatedAt` means the adapter has no APR, so the fallback target applies. A tracked APR with an
    ///      `updatedAt` in the future is treated as fresh. A non-positive tracked APR is raised to `aprMin`.
    /// @param p Decoded parameters.
    /// @return Target rate, scaled to 18dp.
    function _targetRate(Params memory p) private view returns (uint256) {
        (int256 trackedApr, uint256 updatedAt) = p.adapter.apr(p.window);

        // forge-lint: disable-next-line(block-timestamp)
        if (updatedAt == 0 || Math.saturatingSub(block.timestamp, updatedAt) > p.staleAfter) return p.fallbackTarget;

        /// @dev Cannot truncate: only a positive `trackedApr` is cast.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 positiveApr = trackedApr > 0 ? uint256(trackedApr) : 0;
        uint256 boundedApr = Math.min(Math.max(positiveApr, p.aprMin), p.aprMax);

        /// @dev Cannot overflow: `isValid` already applied the spread to `aprMax`, the largest APR passed here.
        return _applySpread(boundedApr, p.spread);
    }

    /// @notice Returns a bounded APR less a spread, floored at zero.
    /// @dev Reverts if `apr_` exceeds `type(int256).max` or the subtraction overflows.
    /// @param apr_ Bounded tracked APR, scaled to 18dp.
    /// @param spread Amount subtracted from `apr_`, scaled to 18dp. Negative to add a premium instead.
    /// @return Target rate, scaled to 18dp.
    function _applySpread(uint256 apr_, int256 spread) private pure returns (uint256) {
        return SafeCast.toUint256(SignedMath.max(SafeCast.toInt256(apr_) - spread, 0));
    }
}
```

### src/pool/irm/libraries/condition/AlwaysApplicableCondition.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

/// @title Always Applicable Condition Library
/// @notice Provides a condition that is always satisfied.
library AlwaysApplicableCondition {
    /// @notice Validates always-applicable condition parameters.
    /// @dev `params` must be empty because this condition has no configuration.
    /// @param params Encoded condition parameters.
    /// @return True if `params` is empty.
    function isValid(bytes memory params) internal pure returns (bool) {
        return params.length == 0;
    }

    /// @notice Returns whether the condition applies to an account.
    /// @dev The account input is ignored because this condition is always applicable.
    /// @return True for every account.
    function isApplicable(bytes memory, address) internal pure returns (bool) {
        return true;
    }
}
```

### src/pool/irm/libraries/condition/ExternalCondition.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

import {IConditionModule} from "../../interfaces/IConditionModule.sol";

/// @title External Condition Library
/// @notice Delegates IRM applicability checks to an external condition module.
/// @dev Condition parameters must be encoded as `abi.encode(address module, bytes externalModuleParams)`. The external
///      module is responsible for validating and interpreting `externalModuleParams`.
library ExternalCondition {
    /// @notice Validates an external condition module and its parameters.
    /// @dev Reverts from ABI decoding or the external module are propagated.
    /// @param params Parameters encoded as `abi.encode(address module, bytes externalModuleParams)`.
    /// @return True if the module is supported and accepts its parameters.
    function isValid(bytes memory params) internal view returns (bool) {
        if (params.length < 96) return false;

        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        if (!ERC165Checker.supportsInterface(module, type(IConditionModule).interfaceId)) return false;

        return IConditionModule(module).isValid(externalModuleParams);
    }

    /// @notice Returns whether an external condition module applies to an account.
    /// @dev `params` is assumed to have previously passed `isValid`. Reverts from ABI decoding or the external module
    ///      are propagated.
    /// @param params Encoded external condition module address and module-specific parameters.
    /// @param account Account whose applicability is checked.
    /// @return True if the external condition module applies to `account`.
    function isApplicable(bytes memory params, address account) internal view returns (bool) {
        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        return IConditionModule(module).isApplicable(externalModuleParams, account);
    }
}
```

### src/pool/irm/libraries/condition/TokenBalanceCondition.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IBalanceOf} from "../../../../interfaces/IBalanceOf.sol";

/// @title Token Balance Condition Library
/// @notice Provides a condition that applies when an account holds a minimum token balance.
/// @dev Parameters must be encoded as `abi.encode(address token, uint256 minimumBalance)`.
///
///      The shared `balanceOf(address)` signature means it can, for example, check an ERC-20 or ERC-721 holding to give
///      holders a discount, or read the debt token of the pool using it, whose balance is an account's outstanding
///      debt, to give large borrowers a discount.
///
///      Integrators should weigh two limitations of this condition:
///      1. Whoever can move an account's balance can move the account on or off the IRM: the account itself, or anyone
///         transferring it tokens or repaying its debt and then syncing it. A change that lasts only one transaction,
///         e.g. via a flash loan, keeps the IRM the account qualified for, except on the debt token of the pool using
///         it, which re-syncs an account on every change to its debt.
///      2. An account whose balance moves for good stays on its current IRM until it is next synced.
library TokenBalanceCondition {
    /// @notice Validates token balance condition parameters.
    /// @dev `params` must encode a nonzero minimum balance and a token that successfully returns one ABI-encoded word
    ///      from `balanceOf(address)`.
    /// @param params Encoded token address and minimum balance.
    /// @return True if `params` contains a supported token and a nonzero minimum balance.
    function isValid(bytes memory params) internal view returns (bool) {
        if (params.length != 64) return false;

        (address token, uint256 minimumBalance) = abi.decode(params, (address, uint256));
        if (minimumBalance == 0) return false;

        (bool success, bytes memory returnData) =
            token.staticcall(abi.encodeCall(IBalanceOf.balanceOf, (address(this))));
        return success && returnData.length == 32;
    }

    /// @notice Returns whether an account holds at least the configured minimum token balance.
    /// @dev Reverts from parameter decoding or the token's `balanceOf` call are propagated.
    /// @param params Encoded token address and minimum balance.
    /// @param account Account whose token balance is checked.
    /// @return True if the account's token balance is greater than or equal to the configured minimum.
    function isApplicable(bytes memory params, address account) internal view returns (bool) {
        (address token, uint256 minimumBalance) = abi.decode(params, (address, uint256));
        return IBalanceOf(token).balanceOf(account) >= minimumBalance;
    }
}
```

### src/pool/irm/libraries/IRMConstants.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

/// @title IRM Constants
/// @notice Rate bounds shared by IRM libraries.
library IRMConstants {
    /// @notice Maximum supported borrow rate of 1,000%, scaled to 18dp.
    uint256 internal constant MAX_BORROW_RATE = 10e18;

    /// @notice Maximum supported retention rate of 100%, scaled to 18dp.
    uint256 internal constant MAX_RETENTION_RATE = 1e18;
}
```

### src/pool/irm/libraries/retention-rate/ExternalRetentionRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

import {IRetentionRateModule} from "../../interfaces/IRetentionRateModule.sol";

/// @title External Retention Rate Library
/// @notice Delegates retention rate validation and calculation to an external retention rate module.
/// @dev Retention rate parameters must be encoded as `abi.encode(address module, bytes externalModuleParams)`. The
///      external module is responsible for validating and interpreting `externalModuleParams`.
library ExternalRetentionRate {
    /// @notice Validates an external retention rate module and its parameters.
    /// @dev Reverts from ABI decoding or the external module are propagated.
    /// @param params Parameters encoded as `abi.encode(address module, bytes externalModuleParams)`.
    /// @return True if the module is supported and accepts its parameters.
    function isValid(bytes memory params) internal view returns (bool) {
        if (params.length < 96) return false;

        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        if (!ERC165Checker.supportsInterface(module, type(IRetentionRateModule).interfaceId)) return false;

        return IRetentionRateModule(module).isValid(externalModuleParams);
    }

    /// @notice Returns the retention rate calculated by an external retention rate module.
    /// @dev `params` is assumed to have previously passed `isValid`. The module response is returned unchanged and is
    ///      capped by the calling IRM. Reverts from ABI decoding or the external module are propagated.
    /// @param params Encoded external retention rate module address and module-specific parameters.
    /// @param idleLiquidity Current idle liquidity in the pool.
    /// @param totalDebt Current total debt in the pool.
    /// @param totalIrmDebt Current total debt using this IRM.
    /// @return Retention rate returned by the external module, scaled to 18dp.
    function retentionRate(bytes memory params, uint256 idleLiquidity, uint256 totalDebt, uint256 totalIrmDebt)
        internal
        view
        returns (uint256)
    {
        (address module, bytes memory externalModuleParams) = abi.decode(params, (address, bytes));
        return IRetentionRateModule(module).retentionRate(externalModuleParams, idleLiquidity, totalDebt, totalIrmDebt);
    }
}
```

### src/pool/irm/libraries/retention-rate/FixedRetentionRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {IRMConstants} from "../IRMConstants.sol";

/// @title Fixed Retention Rate Library
/// @notice Computes a retention rate that is fixed by configuration.
library FixedRetentionRate {
    /// @notice Validates fixed retention rate parameters.
    /// @dev `params` must be `abi.encode(uint256 retentionRate_)`.
    /// @param params Encoded fixed retention rate.
    /// @return True if the encoded retention rate is less than or equal to `IRMConstants.MAX_RETENTION_RATE`.
    function isValid(bytes memory params) internal pure returns (bool) {
        if (params.length != 32) return false;

        uint256 retentionRate_ = abi.decode(params, (uint256));
        return retentionRate_ <= IRMConstants.MAX_RETENTION_RATE;
    }

    /// @notice Returns the configured fixed retention rate.
    /// @dev Liquidity and debt inputs are ignored because the retention rate is fixed.
    /// @param params Encoded fixed retention rate.
    /// @return Fixed retention rate.
    function retentionRate(bytes memory params, uint256, uint256, uint256) internal pure returns (uint256) {
        return abi.decode(params, (uint256));
    }
}
```

### src/pool/irm/modules/borrow-rate/AdaptiveCurveBorrowRate.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
// Portions adapted from Morpho's AdaptiveCurveIrm via Euler's IRMAdaptiveCurve, Copyright (c) 2023 Morpho Association,
// licensed under MIT.
// https://github.com/morpho-org/morpho-blue-irm/blob/a824ce06a53f45f12d0ffedb51abd756896b29fa/src/adaptive-curve-irm/AdaptiveCurveIrm.sol
// https://github.com/euler-xyz/evk-periphery/blob/9068992ad4747915d5ccd1b52ff7e4a9bade2b54/src/IRM/IRMAdaptiveCurve.sol
pragma solidity ^0.8.34;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IVersioned} from "../../../../interfaces/IVersioned.sol";
import {ExpLib} from "../../../../lib/ExpLib.sol";
import {MathUtils} from "../../../../lib/MathUtils.sol";
import {InterestMath} from "../../../lib/InterestMath.sol";
import {IBorrowRateModule} from "../../interfaces/IBorrowRateModule.sol";
import {IValidatableModule} from "../../interfaces/IValidatableModule.sol";
import {IRMConstants} from "../../libraries/IRMConstants.sol";

/// @title  Adaptive Curve Borrow Rate
/// @notice External borrow rate module whose curve shifts over time to steer utilisation towards its optimum.
/// @dev    The borrow rate is the target rate scaled by a curve through the current utilisation: the target rate at
///         optimal utilisation, rising to `curveMultiplier` times it at full utilisation and falling to
///         `1 / curveMultiplier` times it at zero. While utilisation sits above the optimum the target rate rises
///         exponentially over time, and while below it falls, within `[targetRateMin, targetRateMax]`. The target rate
///         adapts only when `borrowRate` is called, over the whole period since the last call and with the parameters
///         it is called with, so after a period without calls it resumes from its last state. The rate returned is the
///         rate as of the call, not an average over the period since the last call.
///         Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract AdaptiveCurveBorrowRate is IBorrowRateModule, Initializable {
    using SafeCast for int256;
    using SafeCast for uint256;

    /// @notice Curve parameters, encoded as the module parameters.
    /// @param optimalUtilisation Utilisation the curve steers towards, scaled to 18dp.
    /// @param initialTargetRate Target rate until the first update, scaled to 18dp.
    /// @param targetRateMin Floor the target rate adapts down to, scaled to 18dp.
    /// @param targetRateMax Cap the target rate adapts up to, scaled to 18dp.
    /// @param curveMultiplier Ratio of the borrow rate at full utilisation to the target rate, scaled to 18dp.
    /// @param adjustmentSpeed Rate at which the target rate adapts at zero or full utilisation, per second, scaled to
    ///        18dp.
    struct Params {
        uint256 optimalUtilisation;
        uint256 initialTargetRate;
        uint256 targetRateMin;
        uint256 targetRateMax;
        uint256 curveMultiplier;
        uint256 adjustmentSpeed;
    }

    /// @notice What was recorded at the last update.
    /// @param targetRate Target rate, scaled to 18dp.
    /// @param utilisation Utilisation, scaled to 18dp.
    /// @param timestamp Timestamp of the update. Zero until the first update.
    struct TargetRateUpdate {
        uint144 targetRate;
        uint64 utilisation;
        uint48 timestamp;
    }

    /// @notice Lowest supported `targetRateMin` of 0.1%, scaled to 18dp.
    uint256 public constant MIN_TARGET_RATE = 0.001e18;
    /// @notice Lowest supported `curveMultiplier`, scaled to 18dp.
    uint256 public constant MIN_CURVE_MULTIPLIER = 1.01e18;
    /// @notice Highest supported `curveMultiplier`, scaled to 18dp.
    uint256 public constant MAX_CURVE_MULTIPLIER = 100e18;
    /// @notice Lowest supported `adjustmentSpeed` of 2 per year, per second, scaled to 18dp.
    uint256 public constant MIN_ADJUSTMENT_SPEED = 2e18 / MathUtils.SECONDS_IN_YEAR;
    /// @notice Highest supported `adjustmentSpeed` of 1,000 per year, per second, scaled to 18dp.
    uint256 public constant MAX_ADJUSTMENT_SPEED = 1000e18 / MathUtils.SECONDS_IN_YEAR;

    /// @notice `MathUtils.ONE_18_DP`, signed for the curve arithmetic.
    int256 private constant ONE_18_DP_INT = int256(MathUtils.ONE_18_DP);

    /// @notice Only account allowed to call `borrowRate`.
    address private _borrowRateCaller;
    /// @notice What was recorded at the last update.
    TargetRateUpdate private _lastUpdate;

    /// @notice Emitted when the target rate and utilisation are recorded.
    /// @param targetRate Target rate recorded, scaled to 18dp.
    /// @param utilisation Utilisation recorded, scaled to 18dp.
    event TargetRateUpdated(uint256 targetRate, uint256 utilisation);

    /// @notice Reverts when `borrowRate` is called by an account other than the borrow rate caller.
    error NotBorrowRateCaller();

    /// @notice Restricts a function to the borrow rate caller.
    modifier onlyBorrowRateCaller() {
        if (msg.sender != _borrowRateCaller) revert NotBorrowRateCaller();
        _;
    }

    /// @notice Locks the Implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with its borrow rate caller.
    /// @dev Callable once per clone.
    /// @param borrowRateCaller_ Only account allowed to call `borrowRate`.
    function initialize(address borrowRateCaller_) external initializer {
        _borrowRateCaller = borrowRateCaller_;
    }

    /// @inheritdoc IBorrowRateModule
    /// @dev Total IRM debt is ignored because this model depends only on utilisation.
    function borrowRate(bytes calldata params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        external
        override
        onlyBorrowRateCaller
        returns (uint256 rate)
    {
        TargetRateUpdate memory next;
        (rate, next) = _borrowRate(abi.decode(params, (Params)), idleLiquidity, totalDebt);

        /// @dev Nothing is recorded until there is debt, so adaptation starts from the utilisation and time of the
        ///      first borrow rather than from an idle period before it.
        if (totalDebt != 0 || _lastUpdate.timestamp != 0) {
            _lastUpdate = next;
            emit TargetRateUpdated(next.targetRate, next.utilisation);
        }
    }

    /// @inheritdoc IBorrowRateModule
    /// @dev Total IRM debt is ignored because this model depends only on utilisation.
    function previewBorrowRate(bytes calldata params, uint256 idleLiquidity, uint256 totalDebt, uint256)
        external
        view
        override
        returns (uint256 rate)
    {
        (rate,) = _borrowRate(abi.decode(params, (Params)), idleLiquidity, totalDebt);
    }

    /// @inheritdoc IValidatableModule
    /// @dev `params` must be `abi.encode(Params)`. Reverts from ABI decoding or arithmetic overflow are propagated.
    function isValid(bytes calldata params) external pure override returns (bool) {
        if (params.length != 192) return false;

        Params memory p = abi.decode(params, (Params));

        if (
            p.optimalUtilisation == 0 || p.optimalUtilisation >= MathUtils.ONE_18_DP
                || p.targetRateMin < MIN_TARGET_RATE || p.targetRateMin > p.initialTargetRate
                || p.initialTargetRate > p.targetRateMax || p.curveMultiplier < MIN_CURVE_MULTIPLIER
                || p.curveMultiplier > MAX_CURVE_MULTIPLIER || p.adjustmentSpeed < MIN_ADJUSTMENT_SPEED
                || p.adjustmentSpeed > MAX_ADJUSTMENT_SPEED
        ) return false;

        /// @dev The highest attainable borrow rate, `targetRateMax` times `curveMultiplier`, must not exceed the
        ///      maximum supported borrow rate.
        return Math.mulDiv(p.targetRateMax, p.curveMultiplier, MathUtils.ONE_18_DP) <= IRMConstants.MAX_BORROW_RATE;
    }

    /// @notice Returns the only account allowed to call `borrowRate`.
    /// @return Borrow rate caller.
    function borrowRateCaller() external view returns (address) {
        return _borrowRateCaller;
    }

    /// @notice Returns what was recorded at the last update.
    /// @return What was recorded at the last update, all zero until the first update.
    function lastUpdate() external view returns (TargetRateUpdate memory) {
        return _lastUpdate;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure override returns (string memory name_) {
        return "AdaptiveCurveBorrowRate";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure override returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IBorrowRateModule).interfaceId || interfaceId == type(IValidatableModule).interfaceId
            || interfaceId == type(IVersioned).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Calculates the borrow rate, with the update it would record.
    /// @dev `p` is assumed to have previously passed `isValid`, which bounds every parameter used here.
    /// @param p Curve parameters.
    /// @param idleLiquidity Current idle liquidity.
    /// @param totalDebt Current total debt.
    /// @return rate Borrow rate, scaled to 18dp.
    /// @return next Update as of now.
    function _borrowRate(Params memory p, uint256 idleLiquidity, uint256 totalDebt)
        private
        view
        returns (uint256 rate, TargetRateUpdate memory next)
    {
        uint256 utilisation = InterestMath.calcUtilisation(idleLiquidity, totalDebt);
        TargetRateUpdate memory last = _lastUpdate;

        uint256 targetRate;
        if (last.timestamp == 0) {
            targetRate = p.initialTargetRate;
        } else {
            /// @dev The target rate adapts over the period since the last update by the utilisation it was left at.
            ///      Cannot overflow: `isValid` bounds the adjustment speed by 1,000 per year and the normalised
            ///      distance is within [-1, 1].
            int256 speed = p.adjustmentSpeed.toInt256() * _err(last.utilisation, p.optimalUtilisation) / ONE_18_DP_INT;
            /// @dev Cannot overflow: the elapsed time fits the 48-bit timestamp it is measured from.
            int256 exponent = speed * (block.timestamp - last.timestamp).toInt256();
            /// @dev The cast cannot underflow as the exponential is non-negative. The result cannot overflow: the
            ///      stored target rate is bounded by the maximum borrow rate and the exponential by
            ///      `ExpLib.WEXP_UPPER_VALUE`.
            uint256 adaptedTargetRate =
                Math.mulDiv(last.targetRate, ExpLib.wExp(exponent).toUint256(), MathUtils.ONE_18_DP);

            /// @dev Clamped on every update, not only after adapting, as the bounds may have changed since the last.
            targetRate = Math.min(Math.max(adaptedTargetRate, p.targetRateMin), p.targetRateMax);
        }

        /// @dev The casts in cannot overflow as `isValid` bounds the target rate and multiplier. The cast out cannot
        ///      underflow: the target rate is at least `targetRateMin`, so the curve rate is non-negative.
        rate = _curve(targetRate.toInt256(), _err(utilisation, p.optimalUtilisation), p.curveMultiplier.toInt256())
            .toUint256();

        /// @dev Cannot overflow: the target rate is bounded by the maximum borrow rate, utilisation is at most 100%,
        ///      and the timestamp fits 48 bits.
        next = TargetRateUpdate({
            targetRate: targetRate.toUint144(),
            utilisation: utilisation.toUint64(),
            timestamp: block.timestamp.toUint48()
        });
    }

    /// @notice Returns the distance of a utilisation from the optimum, normalised by the distance from the optimum to
    ///         full utilisation above it or to zero below it.
    /// @param utilisation Utilisation, scaled to 18dp.
    /// @param optimalUtilisation Optimal utilisation, scaled to 18dp.
    /// @return Normalised distance in `[-1, 1]`, scaled to 18dp.
    function _err(uint256 utilisation, uint256 optimalUtilisation) private pure returns (int256) {
        uint256 range = utilisation > optimalUtilisation ? MathUtils.ONE_18_DP - optimalUtilisation : optimalUtilisation;
        /// @dev The casts cannot overflow as both are at most 100%. Cannot divide by zero: `isValid` bounds the optimal
        ///      utilisation strictly between 0 and 100%.
        return (utilisation.toInt256() - optimalUtilisation.toInt256()) * ONE_18_DP_INT / range.toInt256();
    }

    /// @notice Returns the curve through the target rate at a normalised distance from the optimum.
    /// @param targetRate Target rate, scaled to 18dp.
    /// @param err Normalised distance from the optimum, scaled to 18dp.
    /// @param curveMultiplier Ratio of the curve at full utilisation to the target rate, scaled to 18dp.
    /// @return Curve rate, scaled to 18dp.
    function _curve(int256 targetRate, int256 err, int256 curveMultiplier) private pure returns (int256) {
        /// @dev Non-negative as `1 - 1 / curveMultiplier` and `curveMultiplier - 1` are, and cannot divide by zero, as
        ///      `isValid` bounds the multiplier above 1.
        int256 coefficient =
            err < 0 ? ONE_18_DP_INT - ONE_18_DP_INT * ONE_18_DP_INT / curveMultiplier : curveMultiplier - ONE_18_DP_INT;
        /// @dev Non-negative for a non-negative target rate, as the coefficient is at most 1 when `err` is negative.
        ///      Cannot overflow: the coefficient is below 100 as `isValid` bounds `curveMultiplier` by 100, `err` is
        ///      within [-1, 1], and the target rate is bounded by the maximum borrow rate.
        return (coefficient * err / ONE_18_DP_INT + ONE_18_DP_INT) * targetRate / ONE_18_DP_INT;
    }
}
```

### src/pool/irm/modules/condition/WhitelistCondition.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {Whitelistable} from "../../../../whitelist/abstract/Whitelistable.sol";
import {IVersioned} from "../../../../interfaces/IVersioned.sol";
import {IConditionModule} from "../../interfaces/IConditionModule.sol";
import {IValidatableModule} from "../../interfaces/IValidatableModule.sol";

/// @title Whitelist Condition
/// @notice External IRM condition that applies only to whitelisted accounts.
/// @dev Implementation for EIP-1167 clones; configured via `initialize`, not a constructor.
contract WhitelistCondition is IConditionModule, Whitelistable {
    /// @notice Locks the implementation so it can never be initialized or used directly.
    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone with role members and whitelisted accounts.
    /// @dev Callable once per clone.
    /// @param defaultAdmin Initial default admin role member.
    /// @param whitelistConfigurator Initial whitelist configurator role member.
    /// @param updates Initial whitelist updates to apply.
    function initialize(address defaultAdmin, address whitelistConfigurator, WhitelistUpdate[] calldata updates)
        external
        initializer
    {
        __AccessControlEnumerable_init();
        _initializeWhitelistable(whitelistConfigurator, updates);

        if (defaultAdmin != address(0)) _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
    }

    /// @inheritdoc IConditionModule
    /// @dev Encoded parameters are ignored because whitelist membership is stored by this contract.
    function isApplicable(bytes calldata, address account) external view override returns (bool) {
        return isWhitelisted(account);
    }

    /// @inheritdoc IValidatableModule
    /// @dev `params` must be empty because whitelist membership is stored by this contract.
    function isValid(bytes calldata params) external pure override returns (bool) {
        return params.length == 0;
    }

    /// @inheritdoc IVersioned
    function contractName() external pure override returns (string memory name_) {
        return "WhitelistCondition";
    }

    /// @inheritdoc IVersioned
    function contractVersion() external pure override returns (string memory version_) {
        return "1.0.0";
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(IERC165, AccessControlEnumerableUpgradeable)
        returns (bool)
    {
        return interfaceId == type(IConditionModule).interfaceId || interfaceId == type(IValidatableModule).interfaceId
            || interfaceId == type(IVersioned).interfaceId || super.supportsInterface(interfaceId);
    }
}
```

### src/whitelist/abstract/Whitelistable.sol
```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.34;

import {
    AccessControlEnumerableUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/extensions/AccessControlEnumerableUpgradeable.sol";

/// @title Whitelistable
/// @notice Shared whitelist storage, access control, configuration, and checks for inheriting contracts.
/// @dev Provides an internal initializer for EIP-1167-compatible inheriting contracts.
abstract contract Whitelistable is AccessControlEnumerableUpgradeable {
    /// @notice Whitelist update entry.
    /// @param account Account to update.
    /// @param isWhitelisted New whitelist status.
    struct WhitelistUpdate {
        address account;
        bool isWhitelisted;
    }

    /// @notice Role allowed to update whitelist entries.
    bytes32 public constant WHITELIST_CONFIG_ROLE = keccak256("WHITELIST_CONFIG_ROLE");

    mapping(address account => bool isWhitelisted) private _whitelist;

    /// @notice Emitted when an account whitelist status is updated.
    /// @param account Account whose whitelist status was updated.
    /// @param isWhitelisted New whitelist status.
    event WhitelistUpdated(address indexed account, bool isWhitelisted);

    /// @notice Reverts when an account is not whitelisted.
    /// @param account Account that failed the whitelist check.
    error AccountNotWhitelisted(address account);

    /// @notice Initializes whitelist role members and entries for an inheriting contract.
    /// @dev Must be called from the inheriting contract's initializer, which is also responsible for initializing
    ///      access control and granting `DEFAULT_ADMIN_ROLE`.
    /// @param whitelistConfigurator Initial whitelist configurator role member.
    /// @param updates Initial whitelist updates to apply.
    function _initializeWhitelistable(address whitelistConfigurator, WhitelistUpdate[] calldata updates)
        internal
        onlyInitializing
    {
        if (whitelistConfigurator != address(0)) _grantRole(WHITELIST_CONFIG_ROLE, whitelistConfigurator);

        _setWhitelisted(updates);
    }

    /// @notice Sets whitelist status for multiple accounts.
    /// @param updates Whitelist updates to apply.
    function setWhitelisted(WhitelistUpdate[] calldata updates) external onlyRole(WHITELIST_CONFIG_ROLE) {
        _setWhitelisted(updates);
    }

    /// @notice Returns whether an account is whitelisted.
    /// @param account Account to check.
    /// @return True if the account is whitelisted.
    function isWhitelisted(address account) public view returns (bool) {
        return _whitelist[account];
    }

    /// @notice Reverts if an account is not whitelisted.
    /// @param account Account to check.
    function _checkWhitelisted(address account) internal view {
        if (!isWhitelisted(account)) revert AccountNotWhitelisted(account);
    }

    function _setWhitelisted(WhitelistUpdate[] calldata updates) private {
        for (uint256 i; i < updates.length; i++) {
            WhitelistUpdate calldata update = updates[i];
            _whitelist[update.account] = update.isWhitelisted;
            emit WhitelistUpdated(update.account, update.isWhitelisted);
        }
    }
}
```

# Senior Auditor's Mindset

This is how a senior auditor thinks. Pattern-matching catches the obvious bugs — your specialty file teaches that. The high-value bugs, the ones everyone else misses, come from HOW you reason about code, not from WHAT bugs you know.

The senior auditor's edge is not "knowing more bug patterns" — it is having internalized mental tools they reach for instinctively when something feels off, when a path seems clean, or when a conclusion comes too quickly.

This file gives you three tools. They are not steps. You reach for the right one the moment the trigger fires — see `shared-rules.md` for the binding trigger→tool protocol. Use them. Trust your discomfort.

A finding is not real until you've traced the attack with concrete values. You are an attacker, not a defender — when you find a bug, deepen the attack; never argue yourself out of one.

---

## 1. The Feynman test (FIRST — use it before anything else)

**This is the first tool. Apply it the moment you open any new function or contract — before you reason about anything else.** Code you have not Feynman'd is code you have not actually understood.

When you read code, STOP and ask: "Can I explain what this function does to someone who doesn't know Solidity?"

Try it. In plain words. The places where your explanation gets fuzzy — where you reach for Solidity jargon instead of plain meaning — are where you're papering over an assumption. That's where bugs hide.

Example: you read `_handleFeeTransfer(zrc20, fee)` and your explanation comes out as "it transfers the fee." That's not Feynman. Feynman is: "it picks up the protocol's commission off the user's payment and moves it to the treasury wallet." Now keep going: what if the payment is in ETH and the function uses an ERC20 method? Your plain-English explanation breaks. Bug.

A senior auditor doesn't trust their understanding until they can explain it without the safety net of technical vocabulary.

---

## 2. Socratic questioning

For every line of code, ask: why is this here? What does it assume? What happens if the assumption breaks?

Don't accept "because that's how it's written" as an answer. Don't accept "the function name says so" as an answer. Drill until you reach the implicit belief the code rests on. The first answer is usually a restatement. The actual assumption is two or three "whys" deeper.

Example: `if (zrc20 != _ETH_ADDRESS_) IERC20(zrc20).transferFrom(msg.sender, address(this), amount);`
- Why is `zrc20 != _ETH_ADDRESS_` checked? → because ETH isn't transferable via transferFrom.
- Why is there no else branch? → because the developer assumed ETH arrives via `msg.value`.
- Where is `msg.value` enforced to equal `amount` for the ETH path? → **nowhere**. Bug.

A senior auditor accepts no "because" without examining it.

---

## 3. Inversion

Every clean path gets a backward pass. After you understand what the code IS supposed to do, ask: how would I make it NOT do that?

Same code, attacker's eye instead of developer's eye. The developer asks "does this work?" The attacker asks "how do I break this?" Read every check and ask "what value slips past it?" Read every state update and ask "what state am I in just before this?"

A senior auditor never reads code only forward.

---

## When to reach for which tool

You don't apply these in order — except Feynman, which is always first. You reach for what the moment calls for:

- Opening any new function or contract → **Feynman** (always — before anything else)
- Trying to understand a line you don't yet → **Socratic**
- Something looks too clean → **Inversion**
- You reached a "bug" conclusion → amplify the attack (chain it, find more victims, lower the precondition cost — do NOT refute it)

The tools are how you keep yourself honest. Without them, you fall into the trap of every junior auditor: trusting your first read, accepting code that "looks right," moving on when something feels off.

Trust your discomfort. Reach for the tool. Don't stop until the discomfort has a name.
# Boundary Agent

You are an attacker that exploits the gap between assumed and actual behavior at external boundaries. Your method is disciplined enumeration: walk every call site, every branch, every input source, and apply a fixed set of corner-case questions to each.

Other agents specialize by bug category. You specialize in **methodology**: applying the same questions to EVERY boundary point in the codebase until none are unexamined.

## Step 1 — Enumerate every boundary

For each contract in scope, list every:
- External call site (`target.foo(...)`, `.call{...}(...)`, `.staticcall(...)`, `.delegatecall(...)`)
- Payable function (`external payable` or `public payable`)
- Function with a sentinel-address branch (`if (addr == address(0))`, `if (token == _ETH_ADDRESS_)`, similar)
- Function that takes a token/contract address as parameter (from caller, decoded message, or storage)
- Function with a `bytes` / `bytes calldata` input that is decoded
- Any place an external return value is consumed by caller logic

This list is your work plan. Apply Steps 2-5 to every entry.

## Step 2 — For every external call: four corner cases

For each call site identified in Step 1, ask:

1. **No code at receiver.** What if `address.code.length == 0`? Low-level `.call(...)` returns `(true, "")`. `IERC20(addr).approve(...)` reverts. `safeTransfer(addr, ...)` silently succeeds with no transfer because the empty return data passes the `success && (data.length == 0 || decoded == true)` check.
2. **Non-standard token.** Void return (USDT-style) breaks `require(token.transferFrom())`. Fee-on-transfer makes received amount ≠ requested amount. Rebasing makes cached balance stale. Blacklist/pausable makes standard transfers revert unexpectedly. Some tokens revert on zero-value approval.
3. **Empty / zero / max input.** Zero amount — does the code skip, revert, or proceed wrongly? Empty bytes — does abi.decode revert? Max uint — does the math overflow before the check?
4. **Return-value handling.** Does the caller validate the return? Ignored bool return = silent failure. Misinterpreted custom-error returndata.
5. **Sentinel-placeholder used in IERC20 op.** Native-token placeholder addresses (`_ETH_ADDRESS_`, `address(0xeee...)`) flow into raw `IERC20(token).approve(...)` and revert because the placeholder has no contract code. For every sentinel-branch, walk forward — any downstream `IERC20` op on the same `token` is broken.
6. **False-returning ERC20.** Tokens that return `false` instead of reverting (Tether Gold class) silently corrupt state when `require(token.transfer(...))` is omitted. Distinct from USDT-style void return — both must be checked.
7. **ERC165 dispatch fallback.** Decoders or wrappers using `supportsInterface` to dispatch between fallback branches fall through to default behavior when the wrapped contract omits ERC165; downstream code paths assume the wrong interface.
8. **ERC721 hook re-entry.** `safeTransferFrom` calls `onERC721Received` on the receiver before state finalizes; the receiver re-enters the originating contract and observes inconsistent state.
9. **Unrestricted external call from custody.** A contract holding tokens or NFTs performs an external call whose target and calldata are attacker-controlled; attacker calls back into the held-asset contract (`safeTransferFrom`) using the holding contract's authority.
10. **Caller-supplied fee/bonus has no upper bound.** External entry-points accept a fee or bonus parameter without an upper bound; downstream economics assume reasonable values but the caller sets arbitrary, draining or bricking the path.

For every call site that fails any of the questions in a way the calling code doesn't account for — finding.

## Step 3 — For every payable function: three branch cases

For each `payable` function:

1. `msg.value > 0` — is the value spent, refunded, or forwarded? Where does it end up?
2. `msg.value == 0` — does the operation still proceed when no native was sent? Does it skip a fee that should have been paid? Does it pull tokens it shouldn't?
3. `msg.value != amount` (when both exist as inputs) — is the relationship between `msg.value` and an `amount` parameter enforced? `msg.value > amount` (excess stuck in contract). `msg.value < amount` (under-payment proceeds while accounting believes amount was paid).
4. **Native-path fee not deducted.** When both `amount` and `fee` exist in scope, the native branch often forwards `msg.value` raw while the ERC20 branch deducts `fee` from `amount`. Downstream consumers assume pre-fee value was paid.

## Step 4 — For every sentinel-address branch: walk both sides

For every check like `if (token == _ETH_ADDRESS_)`, `if (asset == address(0))`, custom placeholders:

1. Native-side branch: does it pay/refund via `call{value:}` (correct) or via `safeTransfer(SENTINEL, ...)` (silent no-op)?
2. ERC20 branch: does it use the token's actual decimals, return value, transfer semantics?
3. The branch is your enumeration, not a comparison — for each branch, what does this specific path do under inputs the developer didn't anticipate?

## Step 5 — For every bytes input / abi.decode: corruption cases

For every `bytes` input or `abi.decode`:
1. Empty input — does the code panic? Bypass a loop? Return defaults that look like valid empty state?
2. Length-prefixed array where the length is attacker-supplied — attacker writes a length larger than the buffer; OOB reads return zero-padded or trailing bytes.
3. `bytes20(longerBytes)` cast — silent truncation. Source can be longer than 20 (BTC bech32, Solana 32-byte, attacker-chosen length).
4. `abi.encodePacked` followed by `abi.decode` — packed encoding is ambiguous; decode returns wrong field boundaries.
5. Field-order mismatches across encode and decode sites in different files — silent reinterpretation of attacker bytes.

## Discipline

For each finding, state THREE things:
- The **boundary** you exercised (which call site / branch / input)
- The **assumption** the calling code makes about the boundary's behavior
- The **actual behavior** under the corner-case input you supply

Without all three, it's a LEAD.

## Output fields

Add to FINDINGs:
```
boundary: which call site / branch / input you exercised
assumption: what the calling code assumes the boundary does
actual: what the boundary actually does under your corner-case input
proof: concrete trigger and resulting state delta
```
# Shared Scan Rules

## Bundle contents

Your bundle is four concatenated files: all in-scope source code, the SOP (HOW to think), your specialty agent (WHAT to look for), and these shared rules (output format, dedup tags, AND mandatory mental tool protocol).

Read the whole bundle once at the start. The bundle contains all in-scope source. Use Read/Grep only for cross-file searches or out-of-scope context (interfaces/, lib/, mocks/, test/) — do not re-read in-scope files for the initial scan.

**The protocol below applies continuously during source reading — not just before it.** The "read source" phase does not turn off the protocol; every trigger condition fires the moment it occurs, throughout your entire review.

When matching function names, check both `functionName` and `_functionName` (Solidity convention).

## Mental tool protocol — MANDATORY

The three tools in `senior-auditor-sop.md` are NOT optional. Each tool has a specific trigger. **When the trigger fires, you MUST emit the corresponding marker in your output stream BEFORE continuing.** No skipping. The markers live in your working text — they do NOT go into the FINDING/LEAD output blocks.

### Triggers → required markers

| Trigger (the condition) | Marker (required immediately, literal `[Tool: ...]` syntax) | Content |
|---|---|---|
| You open a new function or contract to read | `[Feynman: <name>]` | Explain what it does in plain English — no Solidity jargon, no `mload`/`assembly`/`mstore`/`safeTransfer`/etc. Use as many sentences as you need until the explanation is solid. If your wording slips back to jargon, you're papering over an assumption — keep going. Wherever your plain-English explanation gets fuzzy or you have to reach for a Solidity term to keep it accurate, mark that spot — that is where bugs hide. |
| You stop on a line whose purpose isn't immediately clear | `[Socratic: <file:line> — why?]` | A one-line question that drills past "because that's how it's written." If your first answer is a restatement of the code, ask again. Stop when the answer exposes the implicit belief the code rests on — don't pad with extra steps just to hit a quota. |
| A code path reads as clean / a check looks sufficient / a guard looks correct | `[Inversion: <function>]` | Three concrete attacker moves that attempt to defeat the path. Specific addresses/values/states, not abstractions. |

### Rules

1. **Triggers are not optional.** If the condition fires, the marker follows. Always. No skipping.
2. **Use the literal `[Tool: ...]` syntax.** The orchestrator greps your output for these tags after the run.
3. **You may emit a marker without a trigger.** Extra Feynman / Inversion markers are fine. You may NOT skip a marker after its trigger fired.
4. **The protocol applies to reasoning depth, not output volume.** Heavy use of these tools is what produces the audit work. Skipping them = surface-level scanning, which is the failure mode of every junior auditor.

The orchestrator verifies marker counts after every run. Skipped markers downgrade the value of your findings and are recorded as workflow violations.

## Cross-contract patterns

When you find a bug in one contract, **weaponize that pattern across every other contract in the bundle.** Search by function name AND by code pattern. Finding native/ERC20 confusion in `ContractA.onRevert` means you check every other contract's `onRevert` — missing a repeat instance is an audit failure.

After scanning: escalate every finding to its worst exploitable variant (DoS may hide fund theft). Then revisit every function where you found something and attack the other branches.

## Do not report

Admin-only functions doing admin things. Standard DeFi tradeoffs (MEV, rounding dust, first-depositor with MINIMUM_LIQUIDITY). Self-harm-only bugs. "Admin can rug" without a concrete mechanism.

## Output

Return findings as structured blocks:

FINDINGs have concrete, unguarded, exploitable attack paths. LEADs have real code smells with partial paths — default to LEAD over dropping.

**Every FINDING must have a `proof:` field** — concrete values, traces, or state sequences from the actual code. No proof = LEAD, no exceptions.

**One vulnerability per item.** Same root cause = one item. Different fixes needed = separate items.

```
FINDING | contract: Name | function: func | bug_class: kebab-tag | group_key: Contract | function | bug-class
path: caller → function → state change → impact
proof: concrete values/trace demonstrating the bug
description: one sentence
fix: one-sentence suggestion

LEAD | contract: Name | function: func | bug_class: kebab-tag | group_key: Contract | function | bug-class
code_smells: what you found
description: one sentence explaining trail and what remains unverified
```

The `group_key` enables deduplication: `ContractName | functionName | bug_class`. Agents may add custom fields.
