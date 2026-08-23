# ---------------------------------------------------------------------------
# 02-vpc.tf  --  PHASE 2: NETWORKING
# A VPC is your own private slice of the AWS network.
# ---------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block = var.vpc_cidr

  # Required by EKS: pods and nodes need working DNS names.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${local.cluster_name}-vpc" }
}

# The Internet Gateway is the "front door" of the VPC.
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.cluster_name}-igw" }
}

# ---------------- PUBLIC SUBNETS ----------------
# Things here CAN have a public IP. Load balancers live here.
resource "aws_subnet" "public" {
  # for_each loops once per AZ. The key is the AZ name, e.g. "us-east-1a".
  for_each = { for idx, az in local.azs : az => idx }

  vpc_id = aws_vpc.this.id

  # cidrsubnet(base, newbits, netnum) carves a smaller block out of the big one.
  # 10.0.0.0/16 + 8 newbits = /24 blocks. netnum 0,1,2 -> 10.0.0.0/24, 10.0.1.0/24 ...
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value)
  availability_zone = each.key

  # Give instances launched here a public IP automatically.
  map_public_ip_on_launch = true

  tags = {
    Name = "${local.cluster_name}-public-${each.key}"

    # GOTCHA #1: without this tag the AWS Load Balancer Controller will NOT
    # find your subnets and internet-facing Ingress will silently fail.
    "kubernetes.io/role/elb" = "1"
  }
}

# ---------------- PRIVATE SUBNETS ----------------
# No route to the internet gateway. Nodes and pods live here. Much safer.
resource "aws_subnet" "private" {
  for_each = { for idx, az in local.azs : az => idx }

  vpc_id = aws_vpc.this.id
  # +10 offset so private blocks never collide with public ones.
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value + 10)
  availability_zone = each.key

  tags = {
    Name = "${local.cluster_name}-private-${each.key}"

    # Same idea as above but for INTERNAL load balancers.
    "kubernetes.io/role/internal-elb" = "1"
  }
}

# ---------------- NAT GATEWAYS ----------------
# A NAT lets private machines call OUT to the internet (docker pull, yum update)
# while nobody on the internet can call IN. It needs a fixed public IP.
resource "aws_eip" "nat" {
  for_each = var.single_nat_gateway ? toset([local.azs[0]]) : toset(local.azs)

  domain = "vpc"
  tags   = { Name = "${local.cluster_name}-nat-eip-${each.key}" }
}

resource "aws_nat_gateway" "this" {
  for_each = var.single_nat_gateway ? toset([local.azs[0]]) : toset(local.azs)

  allocation_id = aws_eip.nat[each.key].id
  # IMPORTANT: a NAT Gateway must sit in a PUBLIC subnet, even though it serves private ones.
  subnet_id = aws_subnet.public[each.key].id

  tags = { Name = "${local.cluster_name}-nat-${each.key}" }

  # Do not try to build the NAT before the front door exists.
  depends_on = [aws_internet_gateway.this]
}

# ---------------- ROUTE TABLES ----------------
# A route table is a list of "to get to X, go through Y".

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0" # "anywhere else"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = { Name = "${local.cluster_name}-rt-public" }
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  for_each = toset(local.azs)
  vpc_id   = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    # If we only made one NAT, every AZ points at that one. Otherwise each AZ
    # uses its own (no cross-AZ data charges, survives one AZ dying).
    nat_gateway_id = var.single_nat_gateway ? aws_nat_gateway.this[local.azs[0]].id : aws_nat_gateway.this[each.key].id
  }

  tags = { Name = "${local.cluster_name}-rt-private-${each.key}" }
}

resource "aws_route_table_association" "private" {
  for_each       = aws_subnet.private
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[each.key].id
}

# ---------------- VPC ENDPOINTS (cost + security win) ----------------
# Every image pull from ECR and every log line to CloudWatch normally goes
# out through the NAT Gateway, and NAT charges per GB. Endpoints keep that
# traffic inside AWS. The S3 Gateway endpoint is FREE - always turn it on.

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"

  # Gateway endpoints work by injecting routes into route tables.
  route_table_ids = [for rt in aws_route_table.private : rt.id]

  tags = { Name = "${local.cluster_name}-vpce-s3" }
}
