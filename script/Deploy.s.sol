// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {NFTOTCEscrow} from "src/NFTOTCEscrow.sol";

/**
 * @title NFTOTCEscrow Deployment Script
 * @dev Run with:
 * forge script script/Deploy.s.sol:Deploy --rpc-url $BASE --broadcast --verify
 *
 * Required env (see .env.example):
 * - PUNKS_DEPLOYER_KEY, PUNKS_DEPLOYER
 * - ESCROW_NAME, METADATA_URL, TREASURY_WALLET
 * - FEE_TOKEN, FEE_SYMBOL, FEE_DECIMALS
 * - LISTING_FEE, MATCH_FEE, DECLINE_REFUND
 *
 * After deploy, whitelist each NFT collection via addCollection(address).
 */
contract Deploy is Script {
    uint256 private deployerPrivateKey;
    address private deployer;

    function setUp() public {
        deployerPrivateKey = vm.envUint("PUNKS_DEPLOYER_KEY");
        deployer = vm.envAddress("PUNKS_DEPLOYER");
    }

    function run() public {
        string memory escrowName = vm.envString("ESCROW_NAME");
        string memory metadataUrl = vm.envString("METADATA_URL");
        address payable treasury = payable(vm.envAddress("TREASURY_WALLET"));
        address feeToken = vm.envAddress("FEE_TOKEN");
        string memory feeSymbol = vm.envString("FEE_SYMBOL");
        uint8 feeDecimals = uint8(vm.envUint("FEE_DECIMALS"));
        uint256 listingFee = vm.envUint("LISTING_FEE");
        uint256 matchFee = vm.envUint("MATCH_FEE");
        uint256 declineRefund = vm.envUint("DECLINE_REFUND");

        console.log("==============================================");
        console.log("NFTOTCEscrow Deployment Script");
        console.log("==============================================");
        console.log("Deployer:    ", deployer);
        console.log("Treasury:    ", treasury);
        console.log("Fee token:   ", feeToken);
        console.log("Fee symbol:  ", feeSymbol);
        console.log("Listing fee: ", listingFee);
        console.log("Match fee:   ", matchFee);
        console.log("");

        vm.startBroadcast(deployerPrivateKey);

        NFTOTCEscrow escrow = new NFTOTCEscrow(
            escrowName,
            metadataUrl,
            treasury,
            feeToken,
            feeSymbol,
            feeDecimals,
            listingFee,
            matchFee,
            declineRefund
        );

        vm.stopBroadcast();

        console.log("Escrow:          ", address(escrow));
        console.log("Deployed block:  ", escrow.deployedAtBlock());
        console.log("");
        console.log("Next:");
        console.log("  Call addCollection(NFT_ADDRESS) for each approved collection.");
        console.log("  Call setContractURI(URL) if METADATA_URL was left blank.");
        console.log("");
        console.log("DEPLOYMENT COMPLETE");
        console.log("==============================================");
    }
}
