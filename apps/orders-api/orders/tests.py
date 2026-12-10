from django.test import TestCase


class EndpointTests(TestCase):
    def test_health(self):
        response = self.client.get("/health")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"status": "ok"})

    def test_orders_returns_seeded_rows(self):
        response = self.client.get("/orders")
        self.assertEqual(response.status_code, 200)
        items = [order["item"] for order in response.json()["orders"]]
        self.assertEqual(items, ["maize flour 2kg", "cooking oil 1l"])
