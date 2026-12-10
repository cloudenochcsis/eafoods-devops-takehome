from django.db import migrations, models


def seed(apps, schema_editor):
    # Two sample rows so GET /orders shows data on a fresh database
    Order = apps.get_model("orders", "Order")
    Order.objects.create(item="maize flour 2kg", quantity=10)
    Order.objects.create(item="cooking oil 1l", quantity=4)


class Migration(migrations.Migration):
    initial = True
    dependencies = []

    operations = [
        migrations.CreateModel(
            name="Order",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("item", models.CharField(max_length=100)),
                ("quantity", models.IntegerField()),
                ("created_at", models.DateTimeField(auto_now_add=True)),
            ],
        ),
        migrations.RunPython(seed, migrations.RunPython.noop),
    ]
