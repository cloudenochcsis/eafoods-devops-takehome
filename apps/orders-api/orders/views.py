from django.http import JsonResponse
from django.views.decorators.http import require_GET

from .models import Order


@require_GET
def health(request):
    # Does not touch the DB: a DB blip must not make the load balancer kill healthy tasks
    return JsonResponse({"status": "ok"})


@require_GET
def orders(request):
    rows = Order.objects.order_by("id").values("id", "item", "quantity", "created_at")
    return JsonResponse({"orders": list(rows)})
