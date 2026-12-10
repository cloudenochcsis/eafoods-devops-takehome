import os
import secrets
from pathlib import Path

# shortcut: random per-process key is fine while nothing is signed (no sessions, no admin); set DJANGO_SECRET_KEY from Secrets Manager when that changes
SECRET_KEY = os.environ.get("DJANGO_SECRET_KEY") or secrets.token_urlsafe(50)

DEBUG = False

# ALB health checks use the task IP as Host; the task is only reachable from the ALB security group
ALLOWED_HOSTS = ["*"]

INSTALLED_APPS = ["orders"]
ROOT_URLCONF = "config.urls"
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"
# Django defaults to America/Chicago; keep log timestamps in UTC
TIME_ZONE = "UTC"

if os.environ.get("DB_HOST"):
    DATABASES = {
        "default": {
            "ENGINE": "django.db.backends.mysql",
            "HOST": os.environ["DB_HOST"],
            "PORT": os.environ.get("DB_PORT", "3306"),
            "NAME": os.environ["DB_NAME"],
            "USER": os.environ["DB_USER"],
            "PASSWORD": os.environ["DB_PASSWORD"],
            # Encrypt the connection, and give up connecting after 5s when the database is unreachable
            # (this limits connecting only, not a query that stalls afterwards)
            "OPTIONS": {
                "ssl_mode": "REQUIRED",
                "connect_timeout": 5,
                # RDS does not turn strict mode on by default; without it MySQL silently truncates bad data
                "init_command": "SET sql_mode='STRICT_TRANS_TABLES'",
            },
        }
    }
else:
    # No DB_HOST means local tests: SQLite needs no database server
    DATABASES = {
        "default": {
            "ENGINE": "django.db.backends.sqlite3",
            "NAME": Path(__file__).resolve().parent.parent / "db.sqlite3",
        }
    }

# With DEBUG off Django prints no errors by default. Send them to stderr so tracebacks reach CloudWatch Logs.
LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "handlers": {"console": {"class": "logging.StreamHandler"}},
    "root": {"handlers": ["console"], "level": "WARNING"},
}
