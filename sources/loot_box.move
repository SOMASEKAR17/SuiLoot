// ============================================================================
// Module: loot_box::loot_box
//
// A production-ready loot box system for the Sui blockchain.
// Players purchase loot boxes with SUI, then open them using Sui's native
// on-chain randomness to receive randomly generated GameItem NFTs with
// varying rarity levels (Common, Rare, Epic, Legendary).
//
// Features:
//   - Weighted random rarity selection
//   - Deterministic item naming per tier
//   - Pity system via dynamic fields (guaranteed Legendary after 30 opens)
//   - Admin-configurable rarity weights
//   - Full event emission for indexing
// ============================================================================

#[allow(lint(public_entry))]
module loot_box::loot_box {

    // ===== Imports =====
    use sui::coin::{Self, Coin};
    use sui::sui::SUI;
    use sui::balance::{Self, Balance};
    use sui::event;
    use sui::random::{Self, Random};
    use sui::dynamic_field;
    use std::string::{Self, String};

    // ===== Error Codes =====

    /// Payment coin value is less than the configured loot box price.
    const E_INSUFFICIENT_PAYMENT: u64 = 1;
    /// Rarity weights vector is invalid (wrong length or sum != 100).
    const E_INVALID_WEIGHTS: u64 = 2;
    /// Caller is not the owner of the object (reserved for future use).
    #[allow(unused_const)]
    const E_NOT_OWNER: u64 = 3;

    // ===== Rarity Tier Constants =====

    const TIER_COMMON: u8 = 0;
    const TIER_RARE: u8 = 1;
    const TIER_EPIC: u8 = 2;
    const TIER_LEGENDARY: u8 = 3;

    // ===== Rarity Boundary Named Constants =====
    // These document the default cumulative thresholds for reference.
    // Actual boundaries are derived from the weights vector at runtime.

    /// Default boundary: rolls [0, 59] -> Common
    #[allow(unused_const)]
    const RARE_MIN: u8 = 60;
    /// Default boundary: rolls [60, 84] -> Rare
    #[allow(unused_const)]
    const EPIC_MIN: u8 = 85;
    /// Default boundary: rolls [85, 96] -> Epic; [97, 99] -> Legendary
    #[allow(unused_const)]
    const LEGENDARY_MIN: u8 = 97;

    // ===== Power Level Range Constants =====

    const COMMON_POWER_MIN: u64 = 1;
    const COMMON_POWER_MAX: u64 = 10;
    const RARE_POWER_MIN: u64 = 11;
    const RARE_POWER_MAX: u64 = 25;
    const EPIC_POWER_MIN: u64 = 26;
    const EPIC_POWER_MAX: u64 = 40;
    const LEGENDARY_POWER_MIN: u64 = 41;
    const LEGENDARY_POWER_MAX: u64 = 50;

    // ===== Pity System Constants =====

    /// Number of opens before the pity system guarantees a Legendary.
    const PITY_THRESHOLD: u64 = 30;

    // ===== Default Config Constants =====

    /// Default loot box price: 0.1 SUI = 100_000_000 MIST
    const DEFAULT_PRICE: u64 = 100_000_000;

    // =========================================================================
    // STRUCT DEFINITIONS
    // =========================================================================

    /// Shared object storing the global game configuration.
    /// Accessible by everyone; holds pricing, rarity weights, and the treasury.
    public struct GameConfig has key {
        id: UID,
        /// Cost in MIST to purchase one loot box.
        price: u64,
        /// Rarity weights: [common, rare, epic, legendary]. Must sum to 100.
        weights: vector<u8>,
        /// Total number of loot boxes sold.
        total_sold: u64,
        /// Accumulated SUI payments from loot box sales.
        treasury: Balance<SUI>,
    }

    /// Owned object representing an unopened loot box.
    /// Created on purchase, consumed (burned) on open.
    public struct LootBox has key, store {
        id: UID,
        /// Address of the player who purchased this loot box.
        owner: address,
        /// Epoch timestamp when the loot box was purchased.
        purchased_at: u64,
    }

    /// NFT representing an in-game item.
    /// Minted when a loot box is opened; has `key` and `store` for
    /// transferability and marketplace compatibility.
    public struct GameItem has key, store {
        id: UID,
        /// Display name of the item (e.g. "Excalibur").
        name: String,
        /// Rarity tier: 0=Common, 1=Rare, 2=Epic, 3=Legendary.
        rarity_tier: u8,
        /// Power level within the tier's defined range.
        power_level: u64,
        /// Epoch timestamp when the item was minted.
        minted_at: u64,
    }

    /// Capability object granting admin privileges.
    /// Exactly one is created on module init and transferred to the deployer.
    public struct AdminCap has key, store {
        id: UID,
    }

    /// Pity counter stored as a dynamic field on GameConfig, keyed by player address.
    /// Tracks how many loot boxes a player has opened without receiving a Legendary.
    public struct PityCounter has store {
        count: u64,
    }

    // =========================================================================
    // EVENT DEFINITIONS
    // =========================================================================

    /// Emitted when a player successfully purchases a loot box.
    public struct LootBoxPurchased has copy, drop {
        buyer: address,
        loot_box_id: ID,
        price_paid: u64,
    }

    /// Emitted when a loot box is opened and a GameItem is minted.
    public struct ItemMinted has copy, drop {
        item_id: ID,
        rarity_tier: u8,
        power_level: u64,
        owner: address,
    }

    /// Emitted when a GameItem is burned (destroyed).
    public struct ItemBurned has copy, drop {
        item_id: ID,
        owner: address,
    }

    // =========================================================================
    // INITIALIZATION
    // =========================================================================

    /// Module initializer. Called exactly once when the module is published.
    /// Creates the shared GameConfig with default values and transfers
    /// the AdminCap to the deployer.
    fun init(ctx: &mut TxContext) {
        // Build the default rarity weights vector: [60, 25, 12, 3]
        let mut weights = vector::empty<u8>();
        vector::push_back(&mut weights, 60);
        vector::push_back(&mut weights, 25);
        vector::push_back(&mut weights, 12);
        vector::push_back(&mut weights, 3);

        // Create and share the GameConfig object
        let config = GameConfig {
            id: object::new(ctx),
            price: DEFAULT_PRICE,
            weights,
            total_sold: 0,
            treasury: balance::zero<SUI>(),
        };
        transfer::share_object(config);

        // Create the AdminCap and transfer to the module deployer
        let admin_cap = AdminCap {
            id: object::new(ctx),
        };
        transfer::transfer(admin_cap, ctx.sender());
    }

    // =========================================================================
    // CORE FUNCTIONS
    // =========================================================================

    /// Purchase a loot box by paying at least `config.price` in SUI.
    ///
    /// If the payment exceeds the price, the change is split off and
    /// returned to the buyer. The exact price amount is deposited into
    /// the treasury. A new LootBox is created and transferred to the buyer.
    ///
    /// Aborts with `E_INSUFFICIENT_PAYMENT` if the coin value is too low.
    public entry fun purchase_loot_box(
        config: &mut GameConfig,
        payment: Coin<SUI>,
        ctx: &mut TxContext
    ) {
        let payment_value = coin::value(&payment);
        assert!(payment_value >= config.price, E_INSUFFICIENT_PAYMENT);

        let sender = ctx.sender();

        // Handle exact payment vs overpayment
        let mut payment_mut = payment;
        if (payment_value > config.price) {
            // Split off the exact price; the remainder goes back to sender
            let paid_coin = coin::split(&mut payment_mut, config.price, ctx);
            // Return overpayment (the original coin with remaining balance)
            transfer::public_transfer(payment_mut, sender);
            // Deposit the exact price into treasury
            let paid_balance = coin::into_balance(paid_coin);
            balance::join(&mut config.treasury, paid_balance);
        } else {
            // Exact payment — deposit the entire coin
            let paid_balance = coin::into_balance(payment_mut);
            balance::join(&mut config.treasury, paid_balance);
        };

        // Increment total sold
        config.total_sold = config.total_sold + 1;

        // Create the LootBox
        let loot_box = LootBox {
            id: object::new(ctx),
            owner: sender,
            purchased_at: ctx.epoch(),
        };

        let loot_box_id = object::id(&loot_box);

        // Transfer loot box to buyer
        transfer::transfer(loot_box, sender);

        // Emit purchase event
        event::emit(LootBoxPurchased {
            buyer: sender,
            loot_box_id,
            price_paid: config.price,
        });
    }

    /// Open a loot box to receive a randomly generated GameItem NFT.
    ///
    /// CRITICAL: This function is `entry` (NOT `public entry`) to ensure secure
    /// use of on-chain randomness — the RandomGenerator is created inside
    /// this function body and never exposed as a parameter.
    ///
    /// The loot box is consumed (burned) and a new GameItem is minted
    /// with a rarity tier determined by weighted random selection and
    /// a power level randomly chosen within the tier's range.
    ///
    /// **Pity System**: If the player has opened >= 30 boxes without
    /// receiving a Legendary, the rarity is overridden to Legendary
    /// and the counter resets.
    entry fun open_loot_box(
        loot_box: LootBox,
        config: &mut GameConfig,
        r: &Random,
        ctx: &mut TxContext
    ) {
        let sender = ctx.sender();

        // --- Step a: Create RandomGenerator inside function body ---
        let mut gen = random::new_generator(r, ctx);

        // --- Step b: Roll for rarity tier (0-99) ---
        let roll = random::generate_u8_in_range(&mut gen, 0, 99);

        // --- Step c: Determine rarity from roll using cumulative weights ---
        let mut rarity_tier = determine_rarity(roll, &config.weights);

        // --- Pity System: Read or create PityCounter for this player ---
        let is_legendary_before_pity = (rarity_tier == TIER_LEGENDARY);

        if (dynamic_field::exists_(&config.id, sender)) {
            // Player has a pity counter already
            let pity: &mut PityCounter = dynamic_field::borrow_mut(&mut config.id, sender);
            pity.count = pity.count + 1;

            if (pity.count >= PITY_THRESHOLD && rarity_tier != TIER_LEGENDARY) {
                // Pity override: force Legendary
                rarity_tier = TIER_LEGENDARY;
            };

            // Reset counter if Legendary is awarded (by roll or pity)
            if (rarity_tier == TIER_LEGENDARY) {
                pity.count = 0;
            };
        } else {
            // First open for this player — create a new PityCounter
            let initial_count = if (is_legendary_before_pity) { 0 } else { 1 };
            dynamic_field::add(&mut config.id, sender, PityCounter { count: initial_count });
        };

        // --- Step d: Roll power level within the tier's range ---
        let (power_min, power_max) = get_power_range(rarity_tier);
        let power_level = random::generate_u64_in_range(&mut gen, power_min, power_max);

        // --- Step e: Pick item name deterministically ---
        let name_roll = random::generate_u8_in_range(&mut gen, 0, 2);
        let name = get_item_name(rarity_tier, name_roll);

        // --- Step f: Destroy / burn the LootBox ---
        let LootBox { id, owner: _, purchased_at: _ } = loot_box;
        object::delete(id);

        // --- Step g: Mint a new GameItem and transfer to sender ---
        let item = GameItem {
            id: object::new(ctx),
            name,
            rarity_tier,
            power_level,
            minted_at: ctx.epoch(),
        };

        let item_id = object::id(&item);
        transfer::transfer(item, sender);

        // --- Step h: Emit ItemMinted event ---
        event::emit(ItemMinted {
            item_id,
            rarity_tier,
            power_level,
            owner: sender,
        });
    }

    /// Returns the stats of a GameItem as a tuple.
    ///
    /// Pure view function — no state change.
    ///
    /// # Returns
    /// * `(String, u8, u64)` — (name, rarity_tier, power_level)
    public fun get_item_stats(item: &GameItem): (String, u8, u64) {
        (item.name, item.rarity_tier, item.power_level)
    }

    /// Transfer a GameItem to another player.
    ///
    /// Uses `transfer::public_transfer` since GameItem has `store`.
    public entry fun transfer_item(
        item: GameItem,
        recipient: address,
        _ctx: &mut TxContext
    ) {
        transfer::public_transfer(item, recipient);
    }

    /// Burn (permanently destroy) a GameItem.
    ///
    /// The item is destructured, its UID is deleted, and an
    /// `ItemBurned` event is emitted.
    public entry fun burn_item(item: GameItem, ctx: &mut TxContext) {
        let item_id = object::id(&item);
        let sender = ctx.sender();

        let GameItem {
            id,
            name: _,
            rarity_tier: _,
            power_level: _,
            minted_at: _,
        } = item;
        object::delete(id);

        event::emit(ItemBurned {
            item_id,
            owner: sender,
        });
    }

    /// Update the rarity weights (admin only).
    ///
    /// The new weights vector must have exactly 4 elements that sum to 100.
    /// Aborts with `E_INVALID_WEIGHTS` otherwise.
    public entry fun update_rarity_weights(
        _cap: &AdminCap,
        config: &mut GameConfig,
        new_weights: vector<u8>,
        _ctx: &mut TxContext
    ) {
        assert!(vector::length(&new_weights) == 4, E_INVALID_WEIGHTS);

        let w0 = *vector::borrow(&new_weights, 0);
        let w1 = *vector::borrow(&new_weights, 1);
        let w2 = *vector::borrow(&new_weights, 2);
        let w3 = *vector::borrow(&new_weights, 3);
        let sum = (w0 as u64) + (w1 as u64) + (w2 as u64) + (w3 as u64);
        assert!(sum == 100, E_INVALID_WEIGHTS);

        config.weights = new_weights;
    }

    // =========================================================================
    // HELPER / INTERNAL FUNCTIONS
    // =========================================================================

    /// Determine rarity tier from a random roll [0, 99] using cumulative weights.
    ///
    /// weights[0] = common weight, weights[1] = rare, weights[2] = epic, weights[3] = legendary
    ///
    ///   roll in [0, weights[0]-1]                          -> Common  (0)
    ///   roll in [weights[0], weights[0]+weights[1]-1]      -> Rare    (1)
    ///   roll in [above, above+weights[2]-1]                -> Epic    (2)
    ///   roll in [above, 99]                                -> Legendary(3)
    fun determine_rarity(roll: u8, weights: &vector<u8>): u8 {
        let common_w = *vector::borrow(weights, 0);
        let rare_w = *vector::borrow(weights, 1);
        let epic_w = *vector::borrow(weights, 2);

        if (roll < common_w) {
            TIER_COMMON
        } else if (roll < common_w + rare_w) {
            TIER_RARE
        } else if (roll < common_w + rare_w + epic_w) {
            TIER_EPIC
        } else {
            TIER_LEGENDARY
        }
    }

    /// Get the (min, max) power level range for a given rarity tier.
    fun get_power_range(rarity_tier: u8): (u64, u64) {
        if (rarity_tier == TIER_COMMON) {
            (COMMON_POWER_MIN, COMMON_POWER_MAX)
        } else if (rarity_tier == TIER_RARE) {
            (RARE_POWER_MIN, RARE_POWER_MAX)
        } else if (rarity_tier == TIER_EPIC) {
            (EPIC_POWER_MIN, EPIC_POWER_MAX)
        } else {
            (LEGENDARY_POWER_MIN, LEGENDARY_POWER_MAX)
        }
    }

    /// Get an item name deterministically based on rarity tier and a sub-roll [0, 2].
    ///
    /// Common:    "Iron Sword",      "Wooden Shield",   "Leather Boots"
    /// Rare:      "Silver Bow",      "Enchanted Staff",  "Chain Armor"
    /// Epic:      "Dragon Blade",    "Phoenix Cloak",    "Storm Ring"
    /// Legendary: "Excalibur",       "Mjolnir",          "Infinity Gauntlet"
    fun get_item_name(rarity_tier: u8, name_index: u8): String {
        let idx = (name_index % 3);

        if (rarity_tier == TIER_COMMON) {
            if (idx == 0) { string::utf8(b"Iron Sword") }
            else if (idx == 1) { string::utf8(b"Wooden Shield") }
            else { string::utf8(b"Leather Boots") }
        } else if (rarity_tier == TIER_RARE) {
            if (idx == 0) { string::utf8(b"Silver Bow") }
            else if (idx == 1) { string::utf8(b"Enchanted Staff") }
            else { string::utf8(b"Chain Armor") }
        } else if (rarity_tier == TIER_EPIC) {
            if (idx == 0) { string::utf8(b"Dragon Blade") }
            else if (idx == 1) { string::utf8(b"Phoenix Cloak") }
            else { string::utf8(b"Storm Ring") }
        } else {
            if (idx == 0) { string::utf8(b"Excalibur") }
            else if (idx == 1) { string::utf8(b"Mjolnir") }
            else { string::utf8(b"Infinity Gauntlet") }
        }
    }

    // =========================================================================
    // GETTER / VIEW FUNCTIONS
    // =========================================================================

    /// Get the current loot box price in MIST.
    public fun get_price(config: &GameConfig): u64 {
        config.price
    }

    /// Get the current rarity weights vector.
    public fun get_weights(config: &GameConfig): vector<u8> {
        config.weights
    }

    /// Get the total number of loot boxes sold.
    public fun get_total_sold(config: &GameConfig): u64 {
        config.total_sold
    }

    /// Get the current treasury balance in MIST.
    public fun get_treasury_balance(config: &GameConfig): u64 {
        balance::value(&config.treasury)
    }

    // =========================================================================
    // TEST-ONLY HELPERS
    // =========================================================================

    #[test_only]
    /// Create a GameConfig for testing. Calls init internally.
    public fun test_init(ctx: &mut TxContext) {
        init(ctx);
    }

    #[test_only]
    /// Create a GameItem directly for testing purposes.
    public fun create_test_item(
        name: String,
        rarity_tier: u8,
        power_level: u64,
        ctx: &mut TxContext
    ): GameItem {
        GameItem {
            id: object::new(ctx),
            name,
            rarity_tier,
            power_level,
            minted_at: ctx.epoch(),
        }
    }
}