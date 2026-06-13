// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title  NFTOTCEscrow
 * @notice Trustless NFT-for-NFT OTC swap escrow with a configurable fee token.
 *
 *  LISTER   deposits an NFT + pays a non-refundable listing fee to open a trade.
 *  MATCHER  proposes an NFT + pays a match fee to respond to a listing.
 *    accept  → both NFTs swap atomically; match fee goes to treasury.
 *    decline → matcher's NFT returned + partial refund; listing stays open.
 *    cancel  → lister's NFT returned; listing fee forfeited.
 *    expire  → matcher reclaims NFT + full match fee.
 *
 *  Fee token is set once at deploy: address(0) = native ETH, any ERC-20 otherwise.
 *  Every path has a resolution — nothing is ever permanently stuck.
 */
contract NFTOTCEscrow is IERC721Receiver, ReentrancyGuard, Ownable {
    // ── Identity ──────────────────────────────────────────────────────────────

    string public name;
    string public contractURI;

    /// Deployment block. Use as fromBlock for all eth_getLogs — never scan from 0.
    uint256 public immutable deployedAtBlock;

    // ── Fee token ─────────────────────────────────────────────────────────────

    /// address(0) = native ETH. Any other address = ERC-20 fee token.
    address public immutable feeToken;
    string public feeSymbol;
    uint8 public feeDecimals;

    // ── Fee amounts (owner-adjustable, in feeToken units) ─────────────────────

    uint256 public listingFee;
    uint256 public matchFee;
    uint256 public declineRefund;

    address payable public treasury;
    uint256 public accumulatedFees;

    // ── NFT collection whitelist ──────────────────────────────────────────────

    mapping(address => bool) public approvedCollections;
    address[] private _collectionList;

    // ── Listing / Match data ──────────────────────────────────────────────────

    uint256 public constant DEFAULT_DURATION = 7 days;
    uint256 public constant MAX_DURATION = 30 days;

    struct Listing {
        address lister;
        address collection;
        uint256 tokenId;
        uint256 expiry;
        bool active;
    }

    enum MatchStatus {
        Pending,
        Accepted,
        Declined,
        Reclaimed
    }

    struct Match {
        uint256 listingId;
        address matcher;
        address collection;
        uint256 tokenId;
        uint256 feePaid;
        MatchStatus status;
    }

    uint256 public nextListingId;
    uint256 public nextMatchId;

    mapping(uint256 => Listing) public listings;
    mapping(uint256 => Match) public matches;
    mapping(uint256 => uint256[]) public listingMatches;

    uint256[] private _activeListingIds;
    mapping(uint256 => uint256) private _activeListingIndex;

    // ── Events ────────────────────────────────────────────────────────────────

    event NameUpdated(string newName);
    event ContractURIUpdated(string newURI);
    event CollectionAdded(address indexed collection);
    event CollectionRemoved(address indexed collection);
    event TreasuryUpdated(address indexed newTreasury);
    event ListingFeeUpdated(uint256 newFee);
    event MatchFeeUpdated(uint256 newFee);
    event DeclineRefundUpdated(uint256 newRefund);
    event FeesWithdrawn(address indexed to, uint256 amount);
    event Listed(
        uint256 indexed listingId,
        address indexed lister,
        address indexed collection,
        uint256 tokenId,
        uint256 expiry
    );
    event MatchProposed(
        uint256 indexed matchId,
        uint256 indexed listingId,
        address indexed matcher,
        address collection,
        uint256 tokenId
    );
    event MatchAccepted(uint256 indexed matchId, uint256 indexed listingId);
    event MatchDeclined(uint256 indexed matchId, uint256 indexed listingId);
    event MatchReclaimed(uint256 indexed matchId);
    event ListingCancelled(uint256 indexed listingId);

    // ── Errors ────────────────────────────────────────────────────────────────

    error ZeroAddress();
    error WrongFee();
    error NoEthExpected();
    error NotTokenOwner();
    error CollectionNotApproved();
    error CollectionAlreadyApproved();
    error ListingNotActive();
    error ListingExpired();
    error NotLister();
    error NotMatcher();
    error MatchNotPending();
    error CannotMatchOwnListing();
    error ListingStillActive();
    error RefundExceedsFee();
    error NotAnApprovedCollection();
    error TransferFailed();

    // ── Constructor ───────────────────────────────────────────────────────────

    /**
     * @param _name          Display name for this escrow
     * @param _contractURI   URL to contract metadata JSON
     * @param _treasury      Wallet that receives all fees
     * @param _feeToken      address(0) for ETH, ERC-20 address otherwise
     * @param _feeSymbol     Display string e.g. "ETH" "USDC"
     * @param _feeDecimals   18 for ETH/WETH, 6 for USDC
     * @param _listingFee    In smallest token units
     * @param _matchFee      In smallest token units
     * @param _declineRefund Returned to matcher on decline; must be <= matchFee
     */
    constructor(
        string memory _name,
        string memory _contractURI,
        address payable _treasury,
        address _feeToken,
        string memory _feeSymbol,
        uint8 _feeDecimals,
        uint256 _listingFee,
        uint256 _matchFee,
        uint256 _declineRefund
    ) Ownable(msg.sender) {
        if (_treasury == address(0)) revert ZeroAddress();
        if (_declineRefund > _matchFee) revert RefundExceedsFee();

        name = _name;
        contractURI = _contractURI;
        treasury = _treasury;
        feeToken = _feeToken;
        feeSymbol = _feeSymbol;
        feeDecimals = _feeDecimals;
        listingFee = _listingFee;
        matchFee = _matchFee;
        declineRefund = _declineRefund;
        deployedAtBlock = block.number;
    }

    // ── Owner: identity ───────────────────────────────────────────────────────

    function setName(string calldata _name) external onlyOwner {
        name = _name;
        emit NameUpdated(_name);
    }

    function setContractURI(string calldata _uri) external onlyOwner {
        contractURI = _uri;
        emit ContractURIUpdated(_uri);
    }

    // ── Owner: fees + treasury ────────────────────────────────────────────────

    function setTreasury(address payable _treasury) external onlyOwner {
        if (_treasury == address(0)) revert ZeroAddress();
        treasury = _treasury;
        emit TreasuryUpdated(_treasury);
    }

    function setListingFee(uint256 fee) external onlyOwner {
        listingFee = fee;
        emit ListingFeeUpdated(fee);
    }

    function setMatchFee(uint256 fee) external onlyOwner {
        if (declineRefund > fee) revert RefundExceedsFee();
        matchFee = fee;
        emit MatchFeeUpdated(fee);
    }

    function setDeclineRefund(uint256 refund) external onlyOwner {
        if (refund > matchFee) revert RefundExceedsFee();
        declineRefund = refund;
        emit DeclineRefundUpdated(refund);
    }

    function withdrawFees() external onlyOwner nonReentrant {
        uint256 amount = accumulatedFees;
        accumulatedFees = 0;
        _sendFee(payable(treasury), amount);
        emit FeesWithdrawn(treasury, amount);
    }

    // ── Owner: NFT collection whitelist ───────────────────────────────────────

    function addCollection(address collection) external onlyOwner {
        if (collection == address(0)) revert ZeroAddress();
        if (approvedCollections[collection]) revert CollectionAlreadyApproved();
        approvedCollections[collection] = true;
        _collectionList.push(collection);
        emit CollectionAdded(collection);
    }

    function removeCollection(address collection) external onlyOwner {
        if (!approvedCollections[collection]) revert CollectionNotApproved();
        approvedCollections[collection] = false;
        uint256 len = _collectionList.length;
        for (uint256 i = 0; i < len; i++) {
            if (_collectionList[i] == collection) {
                _collectionList[i] = _collectionList[len - 1];
                _collectionList.pop();
                break;
            }
        }
        emit CollectionRemoved(collection);
    }

    // ── Lister functions ──────────────────────────────────────────────────────

    /**
     * @notice List an NFT for swap proposals.
     *
     * ETH fees:    send listingFee as msg.value.
     * ERC-20 fees: call approve(thisContract, listingFee) on the fee token first,
     *              then call this with msg.value = 0.
     *
     * @param collection  NFT contract address (must be approved).
     * @param tokenId     Token ID you are listing.
     * @param duration    Seconds until expiry. 0 = 7 days. Max 30 days.
     */
    function createListing(address collection, uint256 tokenId, uint256 duration)
        external
        payable
        nonReentrant
        returns (uint256 listingId)
    {
        if (!approvedCollections[collection]) revert CollectionNotApproved();
        if (IERC721(collection).ownerOf(tokenId) != msg.sender) revert NotTokenOwner();
        if (duration > MAX_DURATION) duration = MAX_DURATION;

        _takeFee(listingFee);
        accumulatedFees += listingFee; // non-refundable — treasury owns it immediately

        IERC721(collection).safeTransferFrom(msg.sender, address(this), tokenId);

        uint256 expiry = block.timestamp + (duration == 0 ? DEFAULT_DURATION : duration);

        listingId = nextListingId++;
        listings[listingId] = Listing({
            lister: msg.sender,
            collection: collection,
            tokenId: tokenId,
            expiry: expiry,
            active: true
        });

        _activeListingIndex[listingId] = _activeListingIds.length;
        _activeListingIds.push(listingId);

        emit Listed(listingId, msg.sender, collection, tokenId, expiry);
    }

    /**
     * @notice Accept a pending match proposal. Executes the swap atomically.
     */
    function acceptMatch(uint256 matchId) external nonReentrant {
        Match storage m = matches[matchId];
        Listing storage lst = listings[m.listingId];

        if (!lst.active) revert ListingNotActive();
        if (block.timestamp >= lst.expiry) revert ListingExpired();
        if (msg.sender != lst.lister) revert NotLister();
        if (m.status != MatchStatus.Pending) revert MatchNotPending();

        m.status = MatchStatus.Accepted;
        lst.active = false;
        _removeActiveListing(m.listingId);

        accumulatedFees += m.feePaid;

        IERC721(lst.collection).safeTransferFrom(address(this), m.matcher, lst.tokenId);
        IERC721(m.collection).safeTransferFrom(address(this), lst.lister, m.tokenId);

        emit MatchAccepted(matchId, m.listingId);
    }

    /**
     * @notice Decline a match proposal.
     *         Matcher's NFT is returned. Partial fee refund issued. Listing stays open.
     */
    function declineMatch(uint256 matchId) external nonReentrant {
        Match storage m = matches[matchId];
        Listing storage lst = listings[m.listingId];

        if (!lst.active) revert ListingNotActive();
        if (msg.sender != lst.lister) revert NotLister();
        if (m.status != MatchStatus.Pending) revert MatchNotPending();

        m.status = MatchStatus.Declined;

        uint256 refund = declineRefund;
        uint256 toTreasury = m.feePaid - refund;
        accumulatedFees += toTreasury;

        IERC721(m.collection).safeTransferFrom(address(this), m.matcher, m.tokenId);
        if (refund > 0) _sendFee(payable(m.matcher), refund);

        emit MatchDeclined(matchId, m.listingId);
    }

    /**
     * @notice Cancel your listing at any time. Returns your NFT. Listing fee is forfeited.
     *         Anyone can cancel an expired listing so the NFT is never permanently stuck.
     */
    function cancelListing(uint256 listingId) external nonReentrant {
        Listing storage lst = listings[listingId];

        if (!lst.active) revert ListingNotActive();

        bool isMaker = msg.sender == lst.lister;
        bool isExpired = block.timestamp >= lst.expiry;
        if (!isMaker && !isExpired) revert NotLister();

        lst.active = false;
        _removeActiveListing(listingId);

        IERC721(lst.collection).safeTransferFrom(address(this), lst.lister, lst.tokenId);

        emit ListingCancelled(listingId);
    }

    // ── Matcher functions ─────────────────────────────────────────────────────

    /**
     * @notice Propose your NFT as a swap for an active listing.
     *         Your NFT is held in escrow until accepted, declined, or reclaimed.
     *
     * ETH fees:    send matchFee as msg.value.
     * ERC-20 fees: call approve(thisContract, matchFee) on the fee token first.
     *
     * @param listingId   The listing you are responding to.
     * @param collection  Your NFT contract address (must be approved).
     * @param tokenId     Your token ID.
     */
    function proposeMatch(uint256 listingId, address collection, uint256 tokenId)
        external
        payable
        nonReentrant
        returns (uint256 matchId)
    {
        Listing storage lst = listings[listingId];

        if (!lst.active) revert ListingNotActive();
        if (block.timestamp >= lst.expiry) revert ListingExpired();
        if (msg.sender == lst.lister) revert CannotMatchOwnListing();
        if (!approvedCollections[collection]) revert CollectionNotApproved();
        if (IERC721(collection).ownerOf(tokenId) != msg.sender) revert NotTokenOwner();

        _takeFee(matchFee); // held pending — NOT credited to accumulatedFees yet

        IERC721(collection).safeTransferFrom(msg.sender, address(this), tokenId);

        matchId = nextMatchId++;
        matches[matchId] = Match({
            listingId: listingId,
            matcher: msg.sender,
            collection: collection,
            tokenId: tokenId,
            feePaid: matchFee,
            status: MatchStatus.Pending
        });
        listingMatches[listingId].push(matchId);

        emit MatchProposed(matchId, listingId, msg.sender, collection, tokenId);
    }

    /**
     * @notice Reclaim your NFT and full match fee when the listing is closed or expired.
     *         Nothing goes to treasury — you were not declined.
     */
    function reclaimMatch(uint256 matchId) external nonReentrant {
        Match storage m = matches[matchId];
        Listing storage lst = listings[m.listingId];

        if (m.status != MatchStatus.Pending) revert MatchNotPending();
        if (msg.sender != m.matcher) revert NotMatcher();

        bool listingDone = !lst.active;
        bool listingExpired = block.timestamp >= lst.expiry;
        if (!listingDone && !listingExpired) revert ListingStillActive();

        m.status = MatchStatus.Reclaimed;

        IERC721(m.collection).safeTransferFrom(address(this), m.matcher, m.tokenId);
        _sendFee(payable(m.matcher), m.feePaid);

        emit MatchReclaimed(matchId);
    }

    // ── Read ──────────────────────────────────────────────────────────────────

    function getListing(uint256 listingId) external view returns (Listing memory) {
        return listings[listingId];
    }

    function getMatch(uint256 matchId) external view returns (Match memory) {
        return matches[matchId];
    }

    function getListingMatches(uint256 listingId) external view returns (uint256[] memory) {
        return listingMatches[listingId];
    }

    /// @notice All currently active listing IDs. Call this first — no event scanning needed.
    function getActiveListings() external view returns (uint256[] memory) {
        return _activeListingIds;
    }

    /// @notice All approved NFT collection addresses.
    function getCollections() external view returns (address[] memory) {
        return _collectionList;
    }

    // ── ERC721 Receiver ───────────────────────────────────────────────────────

    function onERC721Received(address, address, uint256, bytes calldata)
        external
        view
        override
        returns (bytes4)
    {
        if (!approvedCollections[msg.sender]) revert NotAnApprovedCollection();
        return IERC721Receiver.onERC721Received.selector;
    }

    // ── Internal ──────────────────────────────────────────────────────────────

    /**
     * Validate and pull a fee payment into this contract.
     * Does NOT credit accumulatedFees — callers do that explicitly so listing fees
     * (non-refundable, treasury immediately) and match fees (held pending resolution)
     * are accounted for correctly.
     */
    function _takeFee(uint256 amount) internal {
        if (feeToken == address(0)) {
            if (msg.value != amount) revert WrongFee();
        } else {
            if (msg.value != 0) revert NoEthExpected();
            bool ok = IERC20(feeToken).transferFrom(msg.sender, address(this), amount);
            if (!ok) revert TransferFailed();
        }
    }

    /// Send a fee refund. ETH mode: native transfer. ERC-20 mode: token transfer.
    function _sendFee(address payable to, uint256 amount) internal {
        if (feeToken == address(0)) {
            (bool ok,) = to.call{value: amount}("");
            if (!ok) revert TransferFailed();
        } else {
            bool ok = IERC20(feeToken).transfer(to, amount);
            if (!ok) revert TransferFailed();
        }
    }

    function _removeActiveListing(uint256 listingId) internal {
        uint256 idx = _activeListingIndex[listingId];
        uint256 lastId = _activeListingIds[_activeListingIds.length - 1];
        _activeListingIds[idx] = lastId;
        _activeListingIndex[lastId] = idx;
        _activeListingIds.pop();
        delete _activeListingIndex[listingId];
    }
}
