// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {MockUSDG} from "../src/MockUSDG.sol";
import {SupplierRegistry} from "../src/SupplierRegistry.sol";
import {TradeEscrow} from "../src/TradeEscrow.sol";

contract AttestationDigestTest is Test {
    MockUSDG internal usdg;
    SupplierRegistry internal registry;
    TradeEscrow internal escrow;

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant BUNDLE_HASH = keccak256("ponte-bundle");

    function setUp() public {
        usdg = new MockUSDG(address(this));
        registry = new SupplierRegistry(address(this), IERC20(address(usdg)), 1_000 * 10 ** 6);
        escrow = new TradeEscrow(address(this), registry, address(this), address(this), address(usdg));
    }

    function testHashAttestationUsesTheDocumentedDomainAndTypehash() public {
        vm.chainId(421614);

        bytes32 domainSeparator = keccak256(
            abi.encode(
                DOMAIN_TYPEHASH, keccak256(bytes("Ponte")), keccak256(bytes("1")), block.chainid, address(escrow)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                escrow.DOCUMENT_ATTESTATION_TYPEHASH(),
                uint256(1),
                uint256(0),
                BUNDLE_HASH,
                uint8(91),
                uint64(2_000_000_000),
                uint256(7)
            )
        );
        bytes32 expected = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));

        assertEq(escrow.hashAttestation(1, 0, BUNDLE_HASH, 91, 2_000_000_000, 7), expected);
    }
}
