// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import "src/NFTOTCEscrow.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract MockERC721 is ERC721 {
    constructor() ERC721("Punks", "PUNK") {}

    function mint(address to, uint256 tokenId) external {
        _mint(to, tokenId);
    }
}

contract MockERC20 is ERC20 {
    constructor() ERC20("USD Coin", "USDC") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

/// forge test --match-contract NFTOTCEscrowTest -vvv
contract NFTOTCEscrowTest is Test {
    NFTOTCEscrow escrow;
    MockERC721 punks;
    MockERC721 apes; // a second approved collection
    MockERC721 fakes; // never approved

    address owner = address(this);
    address treasury = makeAddr("treasury");
    address lister = makeAddr("lister");
    address matcher = makeAddr("matcher");
    address stranger = makeAddr("stranger");

    uint256 constant LISTING_FEE = 0.001 ether;
    uint256 constant MATCH_FEE = 0.001 ether;
    uint256 constant DECLINE_REFUND = 0.0005 ether;

    // Token IDs
    uint256 constant LISTER_PUNK = 1;
    uint256 constant MATCHER_APE = 2;

    function setUp() public {
        punks = new MockERC721();
        apes = new MockERC721();
        fakes = new MockERC721();

        escrow = new NFTOTCEscrow(
            "Punks NFT OTC Escrow",
            "",
            payable(treasury),
            address(0), // ETH fees
            "ETH",
            18,
            LISTING_FEE,
            MATCH_FEE,
            DECLINE_REFUND
        );

        escrow.addCollection(address(punks));
        escrow.addCollection(address(apes));

        punks.mint(lister, LISTER_PUNK);
        apes.mint(matcher, MATCHER_APE);

        vm.deal(lister, 1 ether);
        vm.deal(matcher, 1 ether);
    }

    // ── Helpers ─────────────────────────────────────────────────────────────

    function _list() internal returns (uint256 listingId) {
        vm.startPrank(lister);
        punks.approve(address(escrow), LISTER_PUNK);
        listingId = escrow.createListing{value: LISTING_FEE}(address(punks), LISTER_PUNK, 0);
        vm.stopPrank();
    }

    function _propose(uint256 listingId) internal returns (uint256 matchId) {
        vm.startPrank(matcher);
        apes.approve(address(escrow), MATCHER_APE);
        matchId = escrow.proposeMatch{value: MATCH_FEE}(listingId, address(apes), MATCHER_APE);
        vm.stopPrank();
    }

    // ── Deploy / config ───────────────────────────────────────────────────────

    function test_deployState() public view {
        assertEq(escrow.name(), "Punks NFT OTC Escrow");
        assertEq(escrow.treasury(), treasury);
        assertEq(escrow.feeToken(), address(0));
        assertEq(escrow.feeSymbol(), "ETH");
        assertEq(escrow.feeDecimals(), 18);
        assertEq(escrow.listingFee(), LISTING_FEE);
        assertEq(escrow.matchFee(), MATCH_FEE);
        assertEq(escrow.declineRefund(), DECLINE_REFUND);
        assertEq(escrow.deployedAtBlock(), block.number);
        assertEq(escrow.owner(), owner);

        address[] memory cols = escrow.getCollections();
        assertEq(cols.length, 2);
        assertTrue(escrow.approvedCollections(address(punks)));
        assertTrue(escrow.approvedCollections(address(apes)));
    }

    function test_revert_deployZeroTreasury() public {
        vm.expectRevert(NFTOTCEscrow.ZeroAddress.selector);
        new NFTOTCEscrow("x", "", payable(address(0)), address(0), "ETH", 18, 1, 1, 0);
    }

    function test_revert_deployRefundExceedsFee() public {
        vm.expectRevert(NFTOTCEscrow.RefundExceedsFee.selector);
        new NFTOTCEscrow("x", "", payable(treasury), address(0), "ETH", 18, 1, 1, 2);
    }

    // ── createListing ───────────────────────────────────────────────────────

    function test_createListing() public {
        uint256 listingId = _list();

        assertEq(listingId, 0);
        assertEq(escrow.nextListingId(), 1);
        assertEq(punks.ownerOf(LISTER_PUNK), address(escrow));
        assertEq(escrow.accumulatedFees(), LISTING_FEE); // listing fee is immediate
        assertEq(address(escrow).balance, LISTING_FEE);

        NFTOTCEscrow.Listing memory l = escrow.getListing(listingId);
        assertEq(l.lister, lister);
        assertEq(l.collection, address(punks));
        assertEq(l.tokenId, LISTER_PUNK);
        assertEq(l.expiry, block.timestamp + escrow.DEFAULT_DURATION());
        assertTrue(l.active);

        uint256[] memory active = escrow.getActiveListings();
        assertEq(active.length, 1);
        assertEq(active[0], listingId);
    }

    function test_createListing_clampsDuration() public {
        vm.startPrank(lister);
        punks.approve(address(escrow), LISTER_PUNK);
        uint256 listingId = escrow.createListing{value: LISTING_FEE}(address(punks), LISTER_PUNK, 365 days);
        vm.stopPrank();

        NFTOTCEscrow.Listing memory l = escrow.getListing(listingId);
        assertEq(l.expiry, block.timestamp + escrow.MAX_DURATION());
    }

    function test_revert_createListingWrongFee() public {
        vm.startPrank(lister);
        punks.approve(address(escrow), LISTER_PUNK);
        vm.expectRevert(NFTOTCEscrow.WrongFee.selector);
        escrow.createListing{value: LISTING_FEE - 1}(address(punks), LISTER_PUNK, 0);
        vm.stopPrank();
    }

    function test_revert_createListingNotApproved() public {
        fakes.mint(lister, 99);
        vm.startPrank(lister);
        fakes.approve(address(escrow), 99);
        vm.expectRevert(NFTOTCEscrow.CollectionNotApproved.selector);
        escrow.createListing{value: LISTING_FEE}(address(fakes), 99, 0);
        vm.stopPrank();
    }

    function test_revert_createListingNotOwner() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        vm.expectRevert(NFTOTCEscrow.NotTokenOwner.selector);
        escrow.createListing{value: LISTING_FEE}(address(punks), LISTER_PUNK, 0);
    }

    // ── proposeMatch ────────────────────────────────────────────────────────

    function test_proposeMatch() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);

        assertEq(matchId, 0);
        assertEq(apes.ownerOf(MATCHER_APE), address(escrow));
        // match fee held pending — NOT in accumulatedFees yet
        assertEq(escrow.accumulatedFees(), LISTING_FEE);
        assertEq(address(escrow).balance, LISTING_FEE + MATCH_FEE);

        NFTOTCEscrow.Match memory m = escrow.getMatch(matchId);
        assertEq(m.listingId, listingId);
        assertEq(m.matcher, matcher);
        assertEq(m.collection, address(apes));
        assertEq(m.tokenId, MATCHER_APE);
        assertEq(m.feePaid, MATCH_FEE);
        assertEq(uint8(m.status), uint8(NFTOTCEscrow.MatchStatus.Pending));

        uint256[] memory ms = escrow.getListingMatches(listingId);
        assertEq(ms.length, 1);
        assertEq(ms[0], matchId);
    }

    function test_revert_proposeOwnListing() public {
        uint256 listingId = _list();
        punks.mint(lister, 5);
        vm.startPrank(lister);
        punks.approve(address(escrow), 5);
        vm.expectRevert(NFTOTCEscrow.CannotMatchOwnListing.selector);
        escrow.proposeMatch{value: MATCH_FEE}(listingId, address(punks), 5);
        vm.stopPrank();
    }

    function test_revert_proposeExpired() public {
        uint256 listingId = _list();
        vm.warp(block.timestamp + escrow.DEFAULT_DURATION() + 1);
        vm.startPrank(matcher);
        apes.approve(address(escrow), MATCHER_APE);
        vm.expectRevert(NFTOTCEscrow.ListingExpired.selector);
        escrow.proposeMatch{value: MATCH_FEE}(listingId, address(apes), MATCHER_APE);
        vm.stopPrank();
    }

    // ── acceptMatch (atomic swap) ───────────────────────────────────────────

    function test_acceptMatch_swapsAtomically() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);

        vm.prank(lister);
        escrow.acceptMatch(matchId);

        // NFTs swapped
        assertEq(apes.ownerOf(MATCHER_APE), lister);
        assertEq(punks.ownerOf(LISTER_PUNK), matcher);

        // both fees now belong to treasury
        assertEq(escrow.accumulatedFees(), LISTING_FEE + MATCH_FEE);

        NFTOTCEscrow.Match memory m = escrow.getMatch(matchId);
        assertEq(uint8(m.status), uint8(NFTOTCEscrow.MatchStatus.Accepted));
        assertFalse(escrow.getListing(listingId).active);
        assertEq(escrow.getActiveListings().length, 0);
    }

    function test_revert_acceptNotLister() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);
        vm.prank(stranger);
        vm.expectRevert(NFTOTCEscrow.NotLister.selector);
        escrow.acceptMatch(matchId);
    }

    function test_revert_acceptExpired() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);
        vm.warp(block.timestamp + escrow.DEFAULT_DURATION() + 1);
        vm.prank(lister);
        vm.expectRevert(NFTOTCEscrow.ListingExpired.selector);
        escrow.acceptMatch(matchId);
    }

    // ── declineMatch ────────────────────────────────────────────────────────

    function test_declineMatch_refundsAndReturnsNft() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);

        uint256 matcherBalBefore = matcher.balance;

        vm.prank(lister);
        escrow.declineMatch(matchId);

        // NFT back to matcher, partial refund paid
        assertEq(apes.ownerOf(MATCHER_APE), matcher);
        assertEq(matcher.balance, matcherBalBefore + DECLINE_REFUND);

        // treasury keeps listing fee + (matchFee - refund)
        assertEq(escrow.accumulatedFees(), LISTING_FEE + (MATCH_FEE - DECLINE_REFUND));

        NFTOTCEscrow.Match memory m = escrow.getMatch(matchId);
        assertEq(uint8(m.status), uint8(NFTOTCEscrow.MatchStatus.Declined));

        // listing stays open
        assertTrue(escrow.getListing(listingId).active);
        assertEq(escrow.getActiveListings().length, 1);
    }

    function test_revert_declineNotLister() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);
        vm.prank(stranger);
        vm.expectRevert(NFTOTCEscrow.NotLister.selector);
        escrow.declineMatch(matchId);
    }

    // ── cancelListing ───────────────────────────────────────────────────────

    function test_cancelListing_byLister() public {
        uint256 listingId = _list();

        vm.prank(lister);
        escrow.cancelListing(listingId);

        assertEq(punks.ownerOf(LISTER_PUNK), lister);
        assertFalse(escrow.getListing(listingId).active);
        assertEq(escrow.getActiveListings().length, 0);
        // listing fee forfeited
        assertEq(escrow.accumulatedFees(), LISTING_FEE);
    }

    function test_cancelListing_expiredByAnyone() public {
        uint256 listingId = _list();
        vm.warp(block.timestamp + escrow.DEFAULT_DURATION() + 1);

        vm.prank(stranger);
        escrow.cancelListing(listingId);

        assertEq(punks.ownerOf(LISTER_PUNK), lister);
    }

    function test_revert_cancelByStrangerWhileActive() public {
        uint256 listingId = _list();
        vm.prank(stranger);
        vm.expectRevert(NFTOTCEscrow.NotLister.selector);
        escrow.cancelListing(listingId);
    }

    // ── reclaimMatch ────────────────────────────────────────────────────────

    function test_reclaimMatch_afterListingCancelled() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);

        vm.prank(lister);
        escrow.cancelListing(listingId);

        uint256 matcherBalBefore = matcher.balance;
        vm.prank(matcher);
        escrow.reclaimMatch(matchId);

        assertEq(apes.ownerOf(MATCHER_APE), matcher);
        assertEq(matcher.balance, matcherBalBefore + MATCH_FEE); // full refund
        assertEq(uint8(escrow.getMatch(matchId).status), uint8(NFTOTCEscrow.MatchStatus.Reclaimed));
        // treasury only has the listing fee, nothing from the match
        assertEq(escrow.accumulatedFees(), LISTING_FEE);
    }

    function test_reclaimMatch_afterExpiry() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);
        vm.warp(block.timestamp + escrow.DEFAULT_DURATION() + 1);

        uint256 matcherBalBefore = matcher.balance;
        vm.prank(matcher);
        escrow.reclaimMatch(matchId);

        assertEq(apes.ownerOf(MATCHER_APE), matcher);
        assertEq(matcher.balance, matcherBalBefore + MATCH_FEE);
    }

    function test_revert_reclaimWhileActive() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);
        vm.prank(matcher);
        vm.expectRevert(NFTOTCEscrow.ListingStillActive.selector);
        escrow.reclaimMatch(matchId);
    }

    function test_revert_reclaimNotMatcher() public {
        uint256 listingId = _list();
        uint256 matchId = _propose(listingId);
        vm.prank(lister);
        escrow.cancelListing(listingId);
        vm.prank(stranger);
        vm.expectRevert(NFTOTCEscrow.NotMatcher.selector);
        escrow.reclaimMatch(matchId);
    }

    // ── ERC-20 fee mode ─────────────────────────────────────────────────────

    function test_erc20FeeFlow() public {
        MockERC20 usdc = new MockERC20();
        NFTOTCEscrow e = new NFTOTCEscrow(
            "USDC Escrow", "", payable(treasury), address(usdc), "USDC", 6, 1e6, 1e6, 5e5
        );
        e.addCollection(address(punks));
        e.addCollection(address(apes));

        punks.mint(lister, 10);
        apes.mint(matcher, 20);
        usdc.mint(lister, 100e6);
        usdc.mint(matcher, 100e6);

        vm.startPrank(lister);
        punks.approve(address(e), 10);
        usdc.approve(address(e), 1e6);
        uint256 listingId = e.createListing(address(punks), 10, 0); // no msg.value
        vm.stopPrank();

        assertEq(usdc.balanceOf(address(e)), 1e6);

        vm.startPrank(matcher);
        apes.approve(address(e), 20);
        usdc.approve(address(e), 1e6);
        uint256 matchId = e.proposeMatch(listingId, address(apes), 20);
        vm.stopPrank();

        vm.prank(lister);
        e.acceptMatch(matchId);

        assertEq(apes.ownerOf(20), lister);
        assertEq(punks.ownerOf(10), matcher);
        assertEq(e.accumulatedFees(), 2e6);

        e.withdrawFees();
        assertEq(usdc.balanceOf(treasury), 2e6);
        assertEq(e.accumulatedFees(), 0);
    }

    function test_revert_erc20ModeRejectsEth() public {
        MockERC20 usdc = new MockERC20();
        NFTOTCEscrow e = new NFTOTCEscrow(
            "USDC Escrow", "", payable(treasury), address(usdc), "USDC", 6, 1e6, 1e6, 5e5
        );
        e.addCollection(address(punks));
        punks.mint(lister, 11);
        usdc.mint(lister, 100e6);

        vm.startPrank(lister);
        punks.approve(address(e), 11);
        usdc.approve(address(e), 1e6);
        vm.expectRevert(NFTOTCEscrow.NoEthExpected.selector);
        e.createListing{value: 1}(address(punks), 11, 0);
        vm.stopPrank();
    }

    // ── withdrawFees ────────────────────────────────────────────────────────

    function test_withdrawFees() public {
        _list();
        uint256 treasuryBalBefore = treasury.balance;

        escrow.withdrawFees();

        assertEq(treasury.balance, treasuryBalBefore + LISTING_FEE);
        assertEq(escrow.accumulatedFees(), 0);
    }

    function test_revert_withdrawNotOwner() public {
        _list();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        escrow.withdrawFees();
    }

    // ── Owner admin ─────────────────────────────────────────────────────────

    function test_addAndRemoveCollection() public {
        escrow.addCollection(address(fakes));
        assertTrue(escrow.approvedCollections(address(fakes)));
        assertEq(escrow.getCollections().length, 3);

        escrow.removeCollection(address(fakes));
        assertFalse(escrow.approvedCollections(address(fakes)));
        assertEq(escrow.getCollections().length, 2);
    }

    function test_revert_addCollectionTwice() public {
        vm.expectRevert(NFTOTCEscrow.CollectionAlreadyApproved.selector);
        escrow.addCollection(address(punks));
    }

    function test_revert_removeUnapproved() public {
        vm.expectRevert(NFTOTCEscrow.CollectionNotApproved.selector);
        escrow.removeCollection(address(fakes));
    }

    function test_setters() public {
        escrow.setListingFee(0.01 ether);
        assertEq(escrow.listingFee(), 0.01 ether);

        escrow.setMatchFee(0.02 ether);
        assertEq(escrow.matchFee(), 0.02 ether);

        escrow.setDeclineRefund(0.01 ether);
        assertEq(escrow.declineRefund(), 0.01 ether);

        escrow.setTreasury(payable(stranger));
        assertEq(escrow.treasury(), stranger);

        escrow.setName("Renamed");
        assertEq(escrow.name(), "Renamed");

        escrow.setContractURI("ipfs://x");
        assertEq(escrow.contractURI(), "ipfs://x");
    }

    function test_revert_setDeclineRefundAboveMatchFee() public {
        vm.expectRevert(NFTOTCEscrow.RefundExceedsFee.selector);
        escrow.setDeclineRefund(MATCH_FEE + 1);
    }

    function test_revert_setMatchFeeBelowRefund() public {
        vm.expectRevert(NFTOTCEscrow.RefundExceedsFee.selector);
        escrow.setMatchFee(DECLINE_REFUND - 1);
    }

    function test_revert_onlyOwnerAddCollection() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        escrow.addCollection(address(fakes));
    }

    // ── ERC721 receiver guard ───────────────────────────────────────────────

    function test_revert_unapprovedDirectTransfer() public {
        fakes.mint(stranger, 7);
        vm.prank(stranger);
        vm.expectRevert(NFTOTCEscrow.NotAnApprovedCollection.selector);
        fakes.safeTransferFrom(stranger, address(escrow), 7);
    }

    // ── Multiple matchers on one listing ────────────────────────────────────

    function test_multipleMatchersThenAcceptOne() public {
        uint256 listingId = _list();
        uint256 matchId1 = _propose(listingId);

        // second matcher
        address matcher2 = makeAddr("matcher2");
        vm.deal(matcher2, 1 ether);
        apes.mint(matcher2, 3);
        vm.startPrank(matcher2);
        apes.approve(address(escrow), 3);
        uint256 matchId2 = escrow.proposeMatch{value: MATCH_FEE}(listingId, address(apes), 3);
        vm.stopPrank();

        assertEq(escrow.getListingMatches(listingId).length, 2);

        // lister accepts the first
        vm.prank(lister);
        escrow.acceptMatch(matchId1);

        // second matcher reclaims after the listing closed
        uint256 bal = matcher2.balance;
        vm.prank(matcher2);
        escrow.reclaimMatch(matchId2);
        assertEq(apes.ownerOf(3), matcher2);
        assertEq(matcher2.balance, bal + MATCH_FEE);
    }
}
