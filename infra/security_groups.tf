# Security Group Chaining:
# Internet/CloudFront -> API Gateway -> Lambda SG -> Internal ALB SG -> ECS Fargate SG -> RDS PostgreSQL SG (5432)

resource "aws_security_group" "lambda" {
  name        = "${local.name_prefix}-lambda-sg"
  description = "Security group for GraphQL Lambda ENIs in private subnets"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-lambda-sg"
  }
}

resource "aws_security_group" "internal_alb" {
  name        = "${local.name_prefix}-internal-alb-sg"
  description = "Security group for private internal ALB fronting ECS Fargate"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-internal-alb-sg"
  }
}

resource "aws_security_group" "fargate" {
  name        = "${local.name_prefix}-fargate-sg"
  description = "Security group for private ECS Fargate GraphQL tasks"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-fargate-sg"
  }
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "Security group for private RDS PostgreSQL (port 5432 only)"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-rds-sg"
  }
}

# Lambda egress rules
resource "aws_vpc_security_group_egress_rule" "lambda_to_alb" {
  security_group_id            = aws_security_group.lambda.id
  description                  = "Allow Lambda to call internal ALB on HTTP port 80"
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.internal_alb.id
}

resource "aws_vpc_security_group_egress_rule" "lambda_to_rds" {
  security_group_id            = aws_security_group.lambda.id
  description                  = "Allow Lambda to connect to RDS PostgreSQL on port 5432"
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.rds.id
}

resource "aws_vpc_security_group_egress_rule" "lambda_to_https" {
  security_group_id = aws_security_group.lambda.id
  description       = "Allow Lambda outbound HTTPS for Secrets Manager and SNS via NAT"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

# Internal ALB ingress/egress rules
resource "aws_vpc_security_group_ingress_rule" "alb_from_lambda" {
  security_group_id            = aws_security_group.internal_alb.id
  description                  = "Allow internal ALB HTTP traffic strictly from Lambda SG"
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.lambda.id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_fargate" {
  security_group_id            = aws_security_group.internal_alb.id
  description                  = "Forward internal ALB requests to ECS Fargate tasks on port 4000"
  from_port                    = 4000
  to_port                      = 4000
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.fargate.id
}

# ECS Fargate ingress/egress rules
resource "aws_vpc_security_group_ingress_rule" "fargate_from_alb" {
  security_group_id            = aws_security_group.fargate.id
  description                  = "Allow traffic on container port 4000 strictly from internal ALB SG"
  from_port                    = 4000
  to_port                      = 4000
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.internal_alb.id
}

resource "aws_vpc_security_group_egress_rule" "fargate_to_rds" {
  security_group_id            = aws_security_group.fargate.id
  description                  = "Allow ECS Fargate tasks to connect to RDS PostgreSQL on port 5432"
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.rds.id
}

resource "aws_vpc_security_group_egress_rule" "fargate_to_https" {
  security_group_id = aws_security_group.fargate.id
  description       = "Allow ECS Fargate outbound HTTPS for ECR, Secrets Manager, and CloudWatch"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

# RDS PostgreSQL ingress rules (port 5432 strictly from Lambda SG and Fargate SG)
resource "aws_vpc_security_group_ingress_rule" "rds_from_lambda" {
  security_group_id            = aws_security_group.rds.id
  description                  = "Allow PostgreSQL 5432 strictly from Lambda SG"
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.lambda.id
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_fargate" {
  security_group_id            = aws_security_group.rds.id
  description                  = "Allow PostgreSQL 5432 strictly from ECS Fargate SG"
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.fargate.id
}
