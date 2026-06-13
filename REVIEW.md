# Light review — NFTOTCEscrow

**This is a light, informal read-through — NOT an audit.** No formal verification, no fuzzing
campaign, no economic modelling. It's one careful manual pass over `src/NFTOTCEscrow.sol` by a
second set of eyes, written down so a reader knows the contract's trust assumptions and rough
edges before using it. Treat it as a starting point, not a clearance.

- **Scope:** `src/NFTOTCEscrow.sol` only.
- **Method:** manual reading.
- **Severity labels:** Low = real but bounded / no fund loss; Info = behaviour to be aware of.

---

## Findings

### [Low] Changing fee parameters can brick `declineMatch` for older pending matches

`declineMatch` splits the matcher's fee like this:

```solidity
uint256 refund     = declineRefund;        // current contract value
uint256 toTreasury = m.feePaid - refund;   // m.feePaid is snapshotted at proposal time
```

`m.feePaid` is the `matchFee` captured **when the match was proposed**, but `refund` is the
**current** `declineRefund`. The constructor and the setters only enforce
`declineRefund ≤ matchFee` against the *current* `matchFee` — not against fees already locked
into older pending matches.

So this sequence is possible:
1. Match proposed while `matchFee = 1` → `m.feePaid = 1`.
2. Owner raises `matchFee`, then raises `declineRefund` to `2` (passes the `≤ matchFee` check).
3. Lister calls `declineMatch` on the old match → `1 - 2` underflows → **revert** (Solidity
   0.8 checked arithmetic).

**Impact:** no funds are lost, but `declineMatch` is unusable for that match. The matcher's NFT
and fee remain recoverable through other paths: the lister can still `acceptMatch`, or
`cancelListing` (after which the matcher calls `reclaimMatch` for the full fee), or the listing
simply expires and the matcher reclaims. So this is a localized denial of one action, not stuck
funds.

**Mitigation:** don't raise `declineRefund` above the smallest `feePaid` among outstanding
pending matches. A more robust fix would clamp the refund per-match
(`refund = min(declineRefund, m.feePaid)`).

---

### [Info] Non-standard ERC-20s are not supported (no SafeERC20)

`_takeFee` / `_sendFee` call `IERC20.transferFrom` / `transfer` and check the returned `bool`.
Tokens that **don't return a bool** (USDT and some older tokens) will cause the call to
revert/misbehave. **ETH, USDC, and WETH are fine.** If you need a non-standard token as the fee
currency, switch to OpenZeppelin's `SafeERC20`.

### [Info] Fee-on-transfer / rebasing tokens break fee accounting

`_takeFee` credits the **nominal** amount, not the amount actually received. A fee-on-transfer
token would leave the contract holding less than it accounts for, so later refunds could fail or
draw against other users' balances. Don't use fee-on-transfer or rebasing tokens as the fee
token. (ETH and standard fixed-supply ERC-20s are unaffected.)

### [Info] An ETH refund to a contract that rejects ETH can block `declineMatch`

`_sendFee` uses `.call{value:…}` and reverts if the recipient rejects it. A matcher that is a
contract refusing ETH could make `declineMatch` revert. Funds stay recoverable via the
accept / cancel+reclaim / expiry paths, so this is griefing of one action, not a loss.

### [Info] `createListing` silently clamps `duration` to `MAX_DURATION`

Passing a duration above 30 days is silently reduced to 30 days rather than reverting. A UX
surprise, not a vulnerability — worth surfacing in any front-end.

### [Info] Owner trust / centralization

The owner controls the fee amounts, the treasury address, and the collection whitelist. This is
expected for this design. Importantly, the owner **cannot**:
- seize NFTs held in escrow, or
- withdraw matchers' **pending** match fees — `withdrawFees` only moves `accumulatedFees`, and
  pending match fees aren't credited there until a match is accepted or declined.

So the owner is trusted for fee policy, not for custody.

---

## What looks solid

- **Reentrancy:** every state-changing external function is `nonReentrant`, and state is updated
  before external NFT/fee transfers (checks-effects-interactions is followed — e.g. `acceptMatch`
  flips `status` and `active` and removes the active listing before transferring).
- **Fee escrow separation:** listing fees go to the treasury immediately (non-refundable by
  design); match fees are held pending and only credited on accept/decline. This is what keeps
  the owner from being able to touch a matcher's pending fee.
- **No permanently-stuck assets:** expired listings can be cancelled by anyone, and a matcher can
  always `reclaimMatch` once the listing is inactive or expired.
- **Deposit guard:** `onERC721Received` rejects NFTs from non-whitelisted collections, so random
  tokens can't be dumped into the escrow.
- **Atomic swap:** `acceptMatch` transfers both NFTs in one transaction; if either side can't
  receive its NFT, the whole swap reverts.

---

*Again: this is a light informal review, not an audit. For anything holding meaningful value,
get a professional audit.*
