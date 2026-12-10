# One security group per service, so notify-svc has no network path to the database.
# Rules reference other security groups instead of IP ranges wherever possible.

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "Public load balancer"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "orders_api" {
  name        = "${local.name}-orders-api"
  description = "orders-api tasks"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "notify_svc" {
  name        = "${local.name}-notify-svc"
  description = "notify-svc tasks"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "rds" {
  name        = "${local.name}-rds"
  description = "MySQL database"
  vpc_id      = aws_vpc.main.id
}

# --- alb ---

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  description       = "Users reach the site over HTTPS."
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  description       = "Port 80 is open only so the listener can redirect to HTTPS."
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "alb_to_orders_api" {
  description                  = "The load balancer forwards requests and health checks to orders-api."
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.orders_api.id
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
}

resource "aws_vpc_security_group_egress_rule" "alb_to_notify_svc" {
  description                  = "The load balancer forwards requests and health checks to notify-svc."
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.notify_svc.id
  ip_protocol                  = "tcp"
  from_port                    = 3000
  to_port                      = 3000
}

# --- orders-api ---

resource "aws_vpc_security_group_ingress_rule" "orders_api_from_alb" {
  description                  = "Only the load balancer may call the service."
  security_group_id            = aws_security_group.orders_api.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
}

resource "aws_vpc_security_group_egress_rule" "orders_api_to_rds" {
  description                  = "orders-api reads orders from MySQL."
  security_group_id            = aws_security_group.orders_api.id
  referenced_security_group_id = aws_security_group.rds.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}

resource "aws_vpc_security_group_egress_rule" "orders_api_https" {
  description       = "HTTPS out through the NAT gateway to pull the image, ship logs and fetch the DB password."
  security_group_id = aws_security_group.orders_api.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# --- notify-svc ---

resource "aws_vpc_security_group_ingress_rule" "notify_svc_from_alb" {
  description                  = "Only the load balancer may call the service."
  security_group_id            = aws_security_group.notify_svc.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 3000
  to_port                      = 3000
}

resource "aws_vpc_security_group_egress_rule" "notify_svc_https" {
  description       = "HTTPS out through the NAT gateway to pull the image and ship logs."
  security_group_id = aws_security_group.notify_svc.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# --- rds ---

resource "aws_vpc_security_group_ingress_rule" "rds_from_orders_api" {
  description                  = "Only orders-api may connect to the database. No egress rule: the database never starts a connection."
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.orders_api.id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
}
