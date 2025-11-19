from fastapi import FastAPI, Depends, HTTPException, UploadFile, File, Header, Request
from fastapi.middleware.cors import CORSMiddleware
from sqlmodel import select
from typing import List
import shutil
import os
from datetime import timedelta
from dotenv import load_dotenv

from .database import init_db, get_session
from .models import User, Product, Order
from .schemas import UserCreate, UserOut, Token, ProductCreate, ProductOut
from .auth import get_password_hash, verify_password, create_access_token, decode_token
from .storage import generate_presigned_put, LOCAL_STORAGE
from .payments import create_payment_intent
import stripe

load_dotenv()

STRIPE_PUBLISHABLE_KEY = os.environ.get("STRIPE_PUBLISHABLE_KEY", "")
STRIPE_WEBHOOK_SECRET = os.environ.get("STRIPE_WEBHOOK_SECRET", "")
stripe.api_key = os.environ.get("STRIPE_SECRET_KEY", "")

app = FastAPI(title="Handcraft Marketplace")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],  # restrict this in production
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

UPLOAD_DIR = "uploaded_images"
os.makedirs(UPLOAD_DIR, exist_ok=True)

@app.on_event("startup")
def on_startup():
    init_db()

def get_current_user(authorization: str = Header(None)):
    if not authorization:
        raise HTTPException(status_code=401, detail="Missing authorization header")
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer":
        raise HTTPException(status_code=401, detail="Invalid auth scheme")
    payload = decode_token(token)
    if not payload:
        raise HTTPException(status_code=401, detail="Invalid token")
    user_id = int(payload.get("sub"))
    return user_id

@app.post("/auth/register", response_model=UserOut)
def register(user: UserCreate, session=Depends(get_session)):
    existing = session.exec(select(User).where((User.username == user.username) | (User.email == user.email))).first()
    if existing:
        raise HTTPException(status_code=400, detail="User already exists")
    db_user = User(username=user.username, email=user.email, hashed_password=get_password_hash(user.password))
    session.add(db_user)
    session.commit()
    session.refresh(db_user)
    return UserOut.from_orm(db_user)

@app.post("/auth/login", response_model=Token)
def login(form: UserCreate, session=Depends(get_session)):
    db_user = session.exec(select(User).where((User.email == form.email) | (User.username == form.username))).first()
    if not db_user or not verify_password(form.password, db_user.hashed_password):
        raise HTTPException(status_code=400, detail="Invalid credentials")
    token = create_access_token(sub=str(db_user.id), expires_delta=timedelta(days=1))
    return Token(access_token=token)

@app.post("/products", response_model=ProductOut)
def create_product(product: ProductCreate, user_id: int = Depends(get_current_user), session=Depends(get_session)):
    db_product = Product(title=product.title, description=product.description, price_cents=product.price_cents, owner_id=user_id)
    session.add(db_product)
    session.commit()
    session.refresh(db_product)
    return ProductOut.from_orm(db_product)

@app.get("/products", response_model=List[ProductOut])
def list_products(session=Depends(get_session)):
    products = session.exec(select(Product).order_by(Product.created_at.desc())).all()
    return [ProductOut.from_orm(p) for p in products]

@app.get("/products/{product_id}", response_model=ProductOut)
def get_product(product_id: int, session=Depends(get_session)):
    p = session.get(Product, product_id)
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    return ProductOut.from_orm(p)

@app.get("/upload/presign")
def presign(filename: str, content_type: str = "image/jpeg"):
    key = f"products/{filename}"
    return generate_presigned_put(key=key, content_type=content_type)

@app.post("/upload/local/{key}")
async def upload_local(key: str, file: UploadFile = File(...)):
    file_location = os.path.join(UPLOAD_DIR, os.path.basename(key))
    with open(file_location, "wb") as buffer:
        shutil.copyfileobj(file.file, buffer)
    public_url = f"/static/{os.path.basename(file_location)}"
    return {"public_url": public_url}

from fastapi.staticfiles import StaticFiles
app.mount("/static", StaticFiles(directory=UPLOAD_DIR), name="static")

@app.post("/products/{product_id}/attach-image", response_model=ProductOut)
def attach_image(product_id: int, image_url: str, user_id: int = Depends(get_current_user), session=Depends(get_session)):
    p = session.get(Product, product_id)
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    if p.owner_id != user_id:
        raise HTTPException(status_code=403, detail="Not owner")
    p.image_url = image_url
    session.add(p)
    session.commit()
    session.refresh(p)
    return ProductOut.from_orm(p)

@app.get("/stripe/config")
def stripe_config():
    """
    Return Stripe publishable key for the client to initialize the SDK.
    (Publishable keys are safe to return to clients.)
    """
    return {"publishable_key": STRIPE_PUBLISHABLE_KEY}

@app.post("/orders/create")
def create_order(product_id: int, user_id: int = Depends(get_current_user), session=Depends(get_session)):
    p = session.get(Product, product_id)
    if not p:
        raise HTTPException(status_code=404, detail="Product not found")
    # create order record first
    order = Order(product_id=p.id, buyer_id=user_id, amount_cents=p.price_cents, currency="usd", status="created")
    session.add(order)
    session.commit()
    session.refresh(order)

    # Create Stripe PaymentIntent (attach order id in metadata)
    intent = create_payment_intent(amount_cents=p.price_cents, metadata={"order_id": str(order.id), "product_id": str(p.id), "seller_id": str(p.owner_id)})
    # Save payment_intent_id on order
    order.payment_intent_id = intent.id
    session.add(order)
    session.commit()
    session.refresh(order)

    return {"client_secret": intent.client_secret, "payment_intent_id": intent.id, "order_id": order.id}

@app.post("/webhook/stripe")
async def stripe_webhook(request: Request):
    """
    Stripe webhook endpoint to handle events like payment_intent.succeeded.
    Configure your Stripe webhook endpoint URL in the Stripe dashboard and set STRIPE_WEBHOOK_SECRET.
    """
    payload = await request.body()
    sig_header = request.headers.get("stripe-signature")
    if not STRIPE_WEBHOOK_SECRET:
        raise HTTPException(status_code=500, detail="Stripe webhook signing secret is not configured")
    try:
        event = stripe.Webhook.construct_event(payload=payload, sig_header=sig_header, secret=STRIPE_WEBHOOK_SECRET)
    except ValueError as e:
        # Invalid payload
        raise HTTPException(status_code=400, detail="Invalid payload")
    except stripe.error.SignatureVerificationError as e:
        # Invalid signature
        raise HTTPException(status_code=400, detail="Invalid signature")

    # Handle the event
    if event["type"] == "payment_intent.succeeded":
        intent = event["data"]["object"]
        payment_intent_id = intent.get("id")
        # mark order as paid
        with next(get_session()) as session:
            order = session.exec(select(Order).where(Order.payment_intent_id == payment_intent_id)).first()
            if order:
                order.status = "paid"
                session.add(order)
                session.commit()
    # You can handle other event types here

    return {"received": True}