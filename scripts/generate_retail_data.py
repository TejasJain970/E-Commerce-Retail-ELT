"""Generate synthetic, realistic retail datasets with intentional ELT data-quality issues.

Outputs four CSV files into ``data/raw/``:
1. customers.csv   (~500 rows; includes ~5% missing emails and whitespace issues)
2. products.csv    (~80 rows across 6 retail categories)
3. orders.csv      (~2,500 rows; includes ~3% duplicate rows, NULL payment methods, and TEST_USER rows)
4. order_items.csv (~4,500 rows linked to unique orders and products)
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path
import random
from typing import Sequence


SEED = 42
START_SIGNUP_DATE = date(2024, 1, 1)
END_SIGNUP_DATE = date(2026, 6, 30)
END_ORDER_DATE = date(2026, 11, 30)

NUM_CUSTOMERS = 500
NUM_CUSTOMER_ORDERS = 2419
NUM_TEST_ORDERS = 6
DUPLICATE_ORDER_COUNT = 75  # 75 / (2419 + 6 + 75) = 3.0% duplicate order rows

MISSING_EMAIL_RATE = 0.05
WHITESPACE_ISSUE_RATE = 0.10

FIRST_NAMES = (
    "Aarav", "Maya", "Liam", "Olivia", "Noah", "Emma", "Ethan", "Sophia",
    "Lucas", "Ava", "Mason", "Isabella", "Logan", "Mia", "Elijah", "Amelia",
    "Daniel", "Harper", "Mateo", "Evelyn", "Henry", "Abigail", "Priya", "Rohan",
    "Chloe", "Benjamin", "Zoe", "Alexander", "Nora", "Sebastian", "Hannah", "Leo",
    "Grace", "Julian", "Victoria", "David", "Natalie", "Samuel", "Lily", "Owen",
    "Sofia", "Caleb", "Aria", "Nathan", "Layla", "Isaac", "Camila", "Gabriel",
)

LAST_NAMES = (
    "Sharma", "Patel", "Johnson", "Williams", "Brown", "Jones", "Garcia", "Miller",
    "Davis", "Rodriguez", "Martinez", "Hernandez", "Lopez", "Gonzalez", "Wilson",
    "Anderson", "Thomas", "Taylor", "Moore", "Jackson", "Martin", "Lee", "Perez",
    "Thompson", "White", "Harris", "Sanchez", "Clark", "Ramirez", "Lewis", "Robinson",
    "Walker", "Young", "Allen", "King", "Wright", "Scott", "Torres", "Nguyen",
    "Hill", "Flores", "Green", "Adams", "Nelson", "Baker", "Kim", "Chen", "Singh",
)

EMAIL_DOMAINS = ("gmail.com", "outlook.com", "yahoo.com", "icloud.com", "proton.me")

CITIES = (
    "New York", "Los Angeles", "Chicago", "Houston", "Phoenix",
    "Philadelphia", "San Antonio", "San Diego", "Dallas", "Austin",
    "Seattle", "Denver", "Boston", "Miami", "Atlanta",
    "San Francisco", "Portland", "Nashville", "Charlotte", "Minneapolis",
)

ORDER_STATUSES = ("COMPLETED", "CANCELED", "RETURNED", "PENDING")
ORDER_STATUS_WEIGHTS = (0.77, 0.10, 0.08, 0.05)

PAYMENT_METHODS = ("CREDIT_CARD", "DEBIT_CARD", "PAYPAL", "APPLE_PAY", "GIFT_CARD")
PAYMENT_METHOD_WEIGHTS = (0.42, 0.23, 0.18, 0.12, 0.05)

PRODUCT_CATALOG: tuple[tuple[str, str, float], ...] = (
    # Electronics (14)
    ("Wireless Ergonomic Mouse", "Electronics", 34.99),
    ("Mechanical Backlit Keyboard", "Electronics", 89.99),
    ("7-in-1 USB-C Hub", "Electronics", 44.99),
    ("Active Noise-Canceling Headphones", "Electronics", 149.99),
    ("Portable NVMe SSD 1TB", "Electronics", 109.99),
    ("1080p Streaming Webcam", "Electronics", 59.99),
    ("Wi-Fi Smart Plug 4-Pack", "Electronics", 29.99),
    ("Waterproof Bluetooth Speaker", "Electronics", 54.99),
    ("Fast Wireless Charging Pad", "Electronics", 24.99),
    ("27-Inch IPS Desk Monitor", "Electronics", 249.99),
    ("True Wireless Earbuds", "Electronics", 79.99),
    ("65W GaN Dual-Port Charger", "Electronics", 39.99),
    ("Smart LED Desk Lamp", "Electronics", 49.99),
    ("Braided USB-C Cable 2-Pack", "Electronics", 16.99),
    # Home & Kitchen (14)
    ("Stainless Steel French Press", "Home & Kitchen", 32.99),
    ("Gooseneck Electric Kettle", "Home & Kitchen", 64.99),
    ("12-Inch Cast Iron Skillet", "Home & Kitchen", 39.99),
    ("Digital Countertop Air Fryer", "Home & Kitchen", 119.99),
    ("Glass Food Storage Set 10-Pc", "Home & Kitchen", 36.99),
    ("Matte Ceramic Mug Set 4-Pc", "Home & Kitchen", 28.99),
    ("8-Inch Forged Chef Knife", "Home & Kitchen", 74.99),
    ("High-Speed Countertop Blender", "Home & Kitchen", 94.99),
    ("Bamboo Cutting Board Set", "Home & Kitchen", 26.99),
    ("Linen Throw Blanket", "Home & Kitchen", 45.00),
    ("HEPA Bedroom Air Purifier", "Home & Kitchen", 139.99),
    ("Digital Kitchen Scale", "Home & Kitchen", 19.99),
    ("Cotton Waffle Bath Towel Set", "Home & Kitchen", 52.00),
    ("Silicone Baking Mat 3-Pack", "Home & Kitchen", 15.99),
    # Apparel (14)
    ("Organic Cotton Crewneck Tee", "Apparel", 24.99),
    ("Classic Stretch Denim Jacket", "Apparel", 84.99),
    ("Cushioned Running Socks 3-Pack", "Apparel", 18.99),
    ("Heavyweight Fleece Hoodie", "Apparel", 58.00),
    ("Slim Tapered Chino Pants", "Apparel", 64.50),
    ("Merino Wool Knit Beanie", "Apparel", 29.00),
    ("Packable Rain Windbreaker", "Apparel", 74.99),
    ("Lightweight Athletic Shorts", "Apparel", 34.00),
    ("Oxford Button-Down Shirt", "Apparel", 54.00),
    ("Seamless Ribbed Tank Top", "Apparel", 22.00),
    ("Quilted Puffer Vest", "Apparel", 69.99),
    ("Canvas Everyday Tote Bag", "Apparel", 32.00),
    ("Polarized Classic Sunglasses", "Apparel", 42.00),
    ("Leather Dress Belt", "Apparel", 38.00),
    # Sports & Outdoors (13)
    ("Non-Slip Cork Yoga Mat", "Sports & Outdoors", 48.99),
    ("Insulated Stainless Bottle 32oz", "Sports & Outdoors", 29.99),
    ("Fabric Resistance Bands Set", "Sports & Outdoors", 24.99),
    ("Adjustable Neoprene Dumbbells Pair", "Sports & Outdoors", 68.00),
    ("Rechargeable Camping Lantern", "Sports & Outdoors", 34.99),
    ("Carbon Fiber Trekking Poles", "Sports & Outdoors", 64.99),
    ("Weighted Speed Jump Rope", "Sports & Outdoors", 19.99),
    ("High-Density Foam Roller", "Sports & Outdoors", 27.99),
    ("25L Waterproof Daypack", "Sports & Outdoors", 59.99),
    ("Microfiber Travel Towel", "Sports & Outdoors", 21.50),
    ("Compact Folding Camp Chair", "Sports & Outdoors", 49.99),
    ("Insulated Soft Cooler Bag", "Sports & Outdoors", 44.00),
    ("Bike Front & Rear Light Set", "Sports & Outdoors", 26.99),
    # Beauty & Personal Care (13)
    ("Vitamin C Brightening Serum", "Beauty & Personal Care", 28.99),
    ("Gentle Hydrating Facial Cleanser", "Beauty & Personal Care", 18.50),
    ("Sonic Rechargeable Toothbrush", "Beauty & Personal Care", 69.99),
    ("Broad Spectrum Mineral SPF 50", "Beauty & Personal Care", 22.00),
    ("Ionic Compact Hair Dryer", "Beauty & Personal Care", 59.99),
    ("Precision Cordless Beard Trimmer", "Beauty & Personal Care", 44.99),
    ("Shea Butter Lip Balm 4-Pack", "Beauty & Personal Care", 12.99),
    ("Ceramide Daily Hand Cream", "Beauty & Personal Care", 14.99),
    ("Niacinamide Barrier Moisturizer", "Beauty & Personal Care", 26.00),
    ("Silicone Scalp Massager Brush", "Beauty & Personal Care", 11.99),
    ("Exfoliating Body Scrub", "Beauty & Personal Care", 19.99),
    ("Silk Sleep Eye Mask", "Beauty & Personal Care", 24.00),
    ("Travel Toiletry Dopp Kit", "Beauty & Personal Care", 31.50),
    # Office & Stationery (12)
    ("Hardcover Dotted Journal A5", "Office & Stationery", 16.99),
    ("Fine-Point Gel Pen Set 12-Ct", "Office & Stationery", 14.49),
    ("Bamboo Desktop Organizer", "Office & Stationery", 32.99),
    ("Aluminum Riser Monitor Stand", "Office & Stationery", 46.99),
    ("Extended Felt Desk Mat", "Office & Stationery", 24.99),
    ("Magnetic Dry-Erase Markers 8-Ct", "Office & Stationery", 12.99),
    ("Padded Laptop Sleeve 14-Inch", "Office & Stationery", 27.99),
    ("Anti-Fatigue Standing Desk Mat", "Office & Stationery", 54.99),
    ("Wire Mesh File Tray 3-Tier", "Office & Stationery", 29.99),
    ("Brass Page Flags & Clips Set", "Office & Stationery", 11.49),
    ("Weekly Tear-Off Desk Planner", "Office & Stationery", 15.99),
    ("Adjustable Aluminum Tablet Stand", "Office & Stationery", 23.99),
)


@dataclass(frozen=True)
class Customer:
    customer_id: str
    full_name: str
    email: str
    city: str
    signup_date: date


@dataclass(frozen=True)
class Product:
    product_id: str
    product_name: str
    category: str
    unit_price: float
    cost_price: float


def random_date_between(rng: random.Random, start: date, end: date) -> date:
    """Return a uniformly random date in [start, end]."""
    delta_days = (end - start).days
    return start + timedelta(days=rng.randint(0, delta_days))


def inject_whitespace_noise(value: str, rng: random.Random) -> str:
    """Introduce realistic leading, trailing, or double-internal whitespace."""
    pattern = rng.choice(("leading", "trailing", "both", "double_internal"))
    if pattern == "leading":
        return f"  {value}"
    if pattern == "trailing":
        return f"{value}  "
    if pattern == "both":
        return f" {value} "
    if " " in value:
        return value.replace(" ", "  ", 1)
    return f" {value}"


def generate_customers(rng: random.Random, count: int) -> list[Customer]:
    """Generate customer rows with ~5% missing emails and whitespace issues."""
    missing_email_indices = set(
        rng.sample(range(count), round(count * MISSING_EMAIL_RATE))
    )
    whitespace_indices = set(
        rng.sample(range(count), round(count * WHITESPACE_ISSUE_RATE))
    )

    customers: list[Customer] = []
    for idx in range(count):
        customer_id = f"CUST-{idx + 1:04d}"
        first = rng.choice(FIRST_NAMES)
        last = rng.choice(LAST_NAMES)
        full_name = f"{first} {last}"
        city = rng.choice(CITIES)

        if idx in missing_email_indices:
            email = ""
        else:
            suffix = rng.randint(1, 999) if rng.random() < 0.45 else ""
            domain = rng.choice(EMAIL_DOMAINS)
            email = f"{first.lower()}.{last.lower()}{suffix}@{domain}"

        # Apply whitespace issues across string attributes to mirror messy raw CRM exports.
        if idx in whitespace_indices:
            target_field = rng.choice(("full_name", "city", "email"))
            if target_field == "full_name":
                full_name = inject_whitespace_noise(full_name, rng)
            elif target_field == "city":
                city = inject_whitespace_noise(city, rng)
            elif email:
                email = inject_whitespace_noise(email, rng)
            else:
                full_name = inject_whitespace_noise(full_name, rng)

        signup_date = random_date_between(rng, START_SIGNUP_DATE, END_SIGNUP_DATE)
        customers.append(
            Customer(
                customer_id=customer_id,
                full_name=full_name,
                email=email,
                city=city,
                signup_date=signup_date,
            )
        )
    return customers


def generate_products(rng: random.Random) -> list[Product]:
    """Build the 80-item retail product catalog with realistic unit and cost prices."""
    products: list[Product] = []
    for idx, (name, category, unit_price) in enumerate(PRODUCT_CATALOG, start=1):
        margin_cost_ratio = rng.uniform(0.42, 0.68)
        cost_price = round(unit_price * margin_cost_ratio, 2)
        products.append(
            Product(
                product_id=f"PROD-{idx:03d}",
                product_name=name,
                category=category,
                unit_price=round(unit_price, 2),
                cost_price=cost_price,
            )
        )
    return products


def _choose_payment_method(rng: random.Random, status: str) -> str:
    """Return a payment method, injecting NULLs more frequently on canceled/pending orders."""
    null_prob = 0.18 if status in ("CANCELED", "PENDING") else 0.025
    if rng.random() < null_prob:
        return ""
    return rng.choices(PAYMENT_METHODS, weights=PAYMENT_METHOD_WEIGHTS, k=1)[0]


def generate_orders(
    rng: random.Random,
    customers: Sequence[Customer],
    customer_order_count: int,
    test_order_count: int,
    duplicate_count: int,
) -> tuple[list[dict[str, str]], list[str]]:
    """Generate orders (~2,500 rows) with ~3% exact duplicates, NULL payments, and TEST_USER rows.

    Returns both the full raw order rows (including duplicates) and the list of unique order_ids.
    """
    # Give customers uneven purchase frequencies so RFM and cohort metrics look realistic.
    customer_weights = [rng.paretovariate(1.8) for _ in customers]

    unique_orders: list[dict[str, str]] = []
    order_seq = 1

    for _ in range(customer_order_count):
        customer = rng.choices(customers, weights=customer_weights, k=1)[0]
        order_date = random_date_between(rng, customer.signup_date, END_ORDER_DATE)
        status = rng.choices(ORDER_STATUSES, weights=ORDER_STATUS_WEIGHTS, k=1)[0]
        payment_method = _choose_payment_method(rng, status)

        unique_orders.append(
            {
                "order_id": f"ORD-{order_seq:05d}",
                "customer_id": customer.customer_id,
                "order_date": order_date.isoformat(),
                "order_status": status,
                "payment_method": payment_method,
            }
        )
        order_seq += 1

    for _ in range(test_order_count):
        order_date = random_date_between(rng, START_SIGNUP_DATE, END_ORDER_DATE)
        status = rng.choice(("COMPLETED", "PENDING", "CANCELED"))
        payment_method = "" if status == "PENDING" else "CREDIT_CARD"
        unique_orders.append(
            {
                "order_id": f"ORD-{order_seq:05d}",
                "customer_id": "TEST_USER",
                "order_date": order_date.isoformat(),
                "order_status": status,
                "payment_method": payment_method,
            }
        )
        order_seq += 1

    duplicate_rows = [dict(row) for row in rng.sample(unique_orders, duplicate_count)]
    all_orders = unique_orders + duplicate_rows
    all_orders.sort(key=lambda row: (row["order_date"], row["order_id"]))

    unique_order_ids = [row["order_id"] for row in unique_orders]
    return all_orders, unique_order_ids


def generate_order_items(
    rng: random.Random,
    unique_order_ids: Sequence[str],
    products: Sequence[Product],
) -> list[dict[str, str]]:
    """Generate ~4,500 order line items tied to unique order_ids (avoiding duplicate fan-out)."""
    items: list[dict[str, str]] = []
    item_seq = 1

    # Weighted item count per order yields ~1.86 items/order (~4,510 rows across 2,425 orders).
    items_per_order_choices = (1, 2, 3, 4)
    items_per_order_weights = (0.42, 0.35, 0.18, 0.05)

    quantity_choices = (1, 2, 3, 4, 5)
    quantity_weights = (0.65, 0.22, 0.08, 0.03, 0.02)
    discount_rates = (0.05, 0.10, 0.15, 0.20, 0.25)

    for order_id in unique_order_ids:
        num_items = rng.choices(items_per_order_choices, weights=items_per_order_weights, k=1)[0]
        chosen_products = rng.sample(products, num_items)

        for product in chosen_products:
            quantity = rng.choices(quantity_choices, weights=quantity_weights, k=1)[0]
            gross_amount = product.unit_price * quantity
            if rng.random() < 0.28:
                discount_amount = round(gross_amount * rng.choice(discount_rates), 2)
            else:
                discount_amount = 0.0

            items.append(
                {
                    "item_id": f"ITEM-{item_seq:05d}",
                    "order_id": order_id,
                    "product_id": product.product_id,
                    "quantity": str(quantity),
                    "discount_amount": f"{discount_amount:.2f}",
                }
            )
            item_seq += 1

    return items


def write_csv(path: Path, fieldnames: Sequence[str], rows: Sequence[dict[str, str]]) -> None:
    """Write rows to a UTF-8 CSV file with standard headers."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def main() -> None:
    rng = random.Random(SEED)
    project_root = Path(__file__).resolve().parent.parent
    raw_dir = project_root / "data" / "raw"

    customers = generate_customers(rng, NUM_CUSTOMERS)
    products = generate_products(rng)
    orders, unique_order_ids = generate_orders(
        rng,
        customers=customers,
        customer_order_count=NUM_CUSTOMER_ORDERS,
        test_order_count=NUM_TEST_ORDERS,
        duplicate_count=DUPLICATE_ORDER_COUNT,
    )
    order_items = generate_order_items(rng, unique_order_ids, products)

    customer_rows = [
        {
            "customer_id": c.customer_id,
            "full_name": c.full_name,
            "email": c.email,
            "city": c.city,
            "signup_date": c.signup_date.isoformat(),
        }
        for c in customers
    ]
    product_rows = [
        {
            "product_id": p.product_id,
            "product_name": p.product_name,
            "category": p.category,
            "unit_price": f"{p.unit_price:.2f}",
            "cost_price": f"{p.cost_price:.2f}",
        }
        for p in products
    ]

    write_csv(
        raw_dir / "customers.csv",
        ("customer_id", "full_name", "email", "city", "signup_date"),
        customer_rows,
    )
    write_csv(
        raw_dir / "products.csv",
        ("product_id", "product_name", "category", "unit_price", "cost_price"),
        product_rows,
    )
    write_csv(
        raw_dir / "orders.csv",
        ("order_id", "customer_id", "order_date", "order_status", "payment_method"),
        orders,
    )
    write_csv(
        raw_dir / "order_items.csv",
        ("item_id", "order_id", "product_id", "quantity", "discount_amount"),
        order_items,
    )

    missing_emails = sum(1 for r in customer_rows if r["email"] == "")
    whitespace_rows = sum(
        1
        for r in customer_rows
        if any(
            v != v.strip() or "  " in v
            for v in (r["full_name"], r["email"], r["city"])
        )
    )
    null_payments = sum(1 for r in orders if r["payment_method"] == "")
    test_orders = sum(1 for r in orders if r["customer_id"] == "TEST_USER")
    duplicate_orders = len(orders) - len(unique_order_ids)

    print(f"Generated datasets in: {raw_dir}")
    print(f"  customers.csv   : {len(customer_rows):,} rows "
          f"(missing emails={missing_emails} [{missing_emails / len(customer_rows):.1%}], "
          f"whitespace issues={whitespace_rows})")
    print(f"  products.csv    : {len(product_rows):,} rows")
    print(f"  orders.csv      : {len(orders):,} rows "
          f"(duplicates={duplicate_orders} [{duplicate_orders / len(orders):.1%}], "
          f"NULL payment_method={null_payments}, TEST_USER rows={test_orders})")
    print(f"  order_items.csv : {len(order_items):,} rows")


if __name__ == "__main__":
    main()
