
from fastapi import APIRouter, Depends

from app.security import get_current_user, require_roles

router = APIRouter(prefix="/security", tags=["Security"])


@router.get("/me")
async def current_identity(
    user: dict = Depends(get_current_user),
):
    return {
        "authenticated": True,
        "subject": user.get("sub"),
        "username": user.get("preferred_username"),
        "email": user.get("email"),
        "roles": user.get("realm_access", {}).get("roles", []),
    }


@router.get("/user")
async def user_access(
    user: dict = Depends(
        require_roles("platform-user", "platform-operator", "platform-admin")
    ),
):
    return {"message": "User access granted"}


@router.get("/operator")
async def operator_access(
    user: dict = Depends(
        require_roles("platform-operator", "platform-admin")
    ),
):
    return {"message": "Operator access granted"}


@router.get("/admin")
async def admin_access(
    user: dict = Depends(require_roles("platform-admin")),
):
    return {"message": "Administrator access granted"}
