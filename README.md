# SuiLoot — On-Chain Loot Box System

## Setup
```bash
sui move build
sui client publish --gas-budget 100000000
```

## Usage
```bash
# Purchase a loot box
sui client call --function purchase_loot_box \
  --module loot_box_system \
  --package <PACKAGE_ID> \
  --args <CONFIG_ID> <COIN_ID>

# Open loot box
sui client call --function open_loot_box \
  --module loot_box_system \
  --package <PACKAGE_ID> \
  --args <LOOTBOX_ID> <CONFIG_ID> 0x8
```

## Test
```bash
sui move test
```
```

---

## Instructions Field (in the form)
```
1. Install Sui CLI: https://docs.sui.io/guides/developer/getting-started/sui-install
2. Clone the repository and run: sui move build
3. Deploy to testnet: sui client publish --gas-budget 100000000
4. Note the PackageID and GameConfig shared object ID from the output
5. Purchase a loot box by calling purchase_loot_box with a SUI coin object
6. Open it by calling open_loot_box with the LootBox ID and the 
   Random object at address 0x8
7. View your minted GameItem NFT on Sui Explorer (testnet)
8. Run tests with: sui move test