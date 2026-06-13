# NFTOTCEscrow

A trustless **NFT-for-NFT OTC swap** escrow with a configurable fee token, built for Base
(any EVM chain works). No middleman, no custody by an operator — every path has a refund
route and nothing can get permanently stuck.

- **Lister** deposits an NFT + pays a non-refundable listing fee to open a trade.
- **Matcher** proposes their NFT + pays a match fee to respond.
- Lister **accepts** → both NFTs swap atomically on-chain; match fee goes to treasury.
- Lister **declines** → matcher's NFT returned + a partial fee refund; listing stays open.
- Lister **cancels** → lister's NFT returned; listing fee forfeited.
- **No response** → after expiry, matcher calls `reclaimMatch()` for NFT + full fee back.

Fees are paid in **ETH or any ERC-20** (USDC, WETH, …), chosen once at deploy.

> ⚠️ This contract has **not** been formally audited. It has had a light, informal
> read-through — see [`REVIEW.md`](./REVIEW.md). Use at your own risk.

---

## This repo is a Foundry project

If you're coming from **Remix**, here's the one-paragraph translation. Foundry is a
command-line toolkit. `forge` is the compiler + test runner. Roughly:

| In Remix you…                  | In Foundry you run…                              |
| ------------------------------ | ------------------------------------------------ |
| Compile (hammer icon)          | `forge build`                                    |
| Run unit tests                 | `forge test`                                     |
| Deploy & Run (rocket tab)      | `forge script … --broadcast`                     |
| Open the contract file         | `src/NFTOTCEscrow.sol`                            |
| Manage `import` versions       | `lib/` + `remappings.txt` (already set up here)  |

Everything below is copy-paste-able into a terminal.

### What's in here

```
punks/
├── src/NFTOTCEscrow.sol        # the contract
├── test/NFTOTCEscrow.t.sol     # 36 tests covering every flow
├── script/Deploy.s.sol         # deploy script (reads config from .env)
├── lib/                        # dependencies (forge-std, OpenZeppelin v5.1.0)
├── foundry.toml                # compiler config (solc 0.8.26, optimizer 200)
├── remappings.txt              # import path mappings
├── .env.example                # copy to .env and fill in before deploying
└── REVIEW.md                   # light security read-through
```

---

## 1. Install Foundry

You only do this once per machine.

```bash
curl -L https://foundry.paradigm.xyz | bash
# then restart your terminal (or run the line it prints), and:
foundryup
```

Check it worked:

```bash
forge --version
```

You should see a version string. If `forge: command not found`, open a new terminal so
your shell picks up the new `PATH`.

---

## 2. Get the code

```bash
git clone <this-repo-url> punks
cd punks
```

**Dependencies are vendored** in `lib/`, so a plain clone already has everything you need —
there's no separate install step. If `lib/` is ever empty (or you want to refetch the exact
versions), run:

```bash
forge install foundry-rs/forge-std
forge install OpenZeppelin/openzeppelin-contracts@v5.1.0
```

---

## 3. Build

```bash
forge build
```

Compiles `src/` and `script/`. A green "Compiler run successful!" means you're good.

---

## 4. Run the tests

```bash
forge test          # summary
forge test -vvv     # verbose: shows traces when something fails
```

This ships **36 passing tests** covering the full lifecycle: create listing, propose match,
the atomic accept/swap, decline + partial refund, cancel, reclaim after expiry, the ERC-20
fee path, fee accounting/withdraw, owner access control, and the multi-matcher case.

Run one test or group by name:

```bash
forge test --match-test test_acceptMatch_swapsAtomically -vvv
```

---

## 5. Configure for deployment

Copy the example env file and fill it in:

```bash
cp .env.example .env
```

Open `.env` and set:

| Variable                              | What it is                                                            |
| ------------------------------------- | --------------------------------------------------------------------- |
| `BASE`                                | RPC URL to deploy against (e.g. `https://mainnet.base.org`)           |
| `PUNKS_DEPLOYER` / `PUNKS_DEPLOYER_KEY` | The deploying wallet's address and **private key**                  |
| `ESCROW_NAME`                         | Display name for your escrow                                          |
| `METADATA_URL`                        | URL to a metadata JSON (can be `""` and set later)                    |
| `TREASURY_WALLET`                     | Wallet that receives all fees                                         |
| `FEE_TOKEN`                           | `0x0000…0000` for ETH, or an ERC-20 address (e.g. USDC on Base)       |
| `FEE_SYMBOL` / `FEE_DECIMALS`         | e.g. `"ETH"` / `18`, or `"USDC"` / `6`                                |
| `LISTING_FEE` / `MATCH_FEE`           | Fees in **smallest units** (0.001 ETH = `1000000000000000`; 1 USDC = `1000000`) |
| `DECLINE_REFUND`                      | Refunded to matcher on decline; **must be ≤ `MATCH_FEE`**             |

`.env.example` has ready-to-use ETH and USDC presets.

> 🔐 **Never commit `.env`** — it holds your private key. It's already in `.gitignore`.

---

## 6. Deploy

```bash
source .env
forge script script/Deploy.s.sol:Deploy --rpc-url $BASE --broadcast --verify
```

- `--broadcast` actually sends the transaction (without it, it's a dry run).
- `--verify` publishes the source to the block explorer so people can read it. This needs an
  `ETHERSCAN_API_KEY` for Basescan; drop `--verify` to skip and verify later.

The script prints the deployed contract address — copy it from the output.

---

## 7. After deploying

The escrow starts with **no NFT collections approved**. For each collection you want to
allow, call (from the deployer wallet):

```
addCollection(<NFT_CONTRACT_ADDRESS>)
```

Also:
- `setContractURI("<url>")` if you left `METADATA_URL` blank.
- **ERC-20 fee mode:** users must `approve(<escrow>, <fee>)` on the fee token *and*
  `approve(<escrow>, <tokenId>)` on the NFT before listing/matching — same "approve first"
  step you already do in Remix for NFT transfers, just on two contracts.

You can call these from Basescan's "Write Contract" tab, from Remix (pointed at the deployed
address), or with `cast send`.

---

## Disclaimer

Provided as-is, with no warranty. Not formally audited — only the light read-through in
[`REVIEW.md`](./REVIEW.md). Read that file before putting real value through this contract.
