provider "aws" {
  region = "us-east-2"
}

module "vpc" {
  source = "terraform-aws-modules/vpc/aws"
  name = "my-vpc"
  cidr = "10.0.0.0/16"

  azs             = ["us-east-2a"]
  private_subnets = ["10.0.1.0/24"]
  public_subnets  = ["10.0.101.0/24"]

  enable_nat_gateway = true
  single_nat_gateway = true
  enable_vpn_gateway = false

  tags = {
    Terraform = "true"
    Environment = "dev"
  }
}

data "aws_ami" "ubuntu" {
  most_recent = true

  filter {
    name = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  owners = ["099720109477"] # Canonical
}

resource "aws_security_group" "ec2_sg" {
  name        = "ec2-sg"
  description = "SG for EC2 instances to allow HTTP from ELB"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "Allow HTTP from ELB"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.elb_sg.id]
    #cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Terraform = "true"
    Environment = "dev"
    Name = "ec2-sg"
  }
}

resource "aws_instance" "my_instances" {
  count         = 2
  ami           = data.aws_ami.ubuntu.id
  instance_type = "t3.micro"

  subnet_id = module.vpc.private_subnets[0]
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]

  user_data = <<-EOF
              #!/bin/bash
              exec > >(tee /var/log/user-data.log|logger -t user-data -s 2>/dev/console) 2>&1

              echo "Starting user data script..."
              apt-get update -y
              apt-get install -y nginx

              # Crear página web con información de la instancia
              cat > /var/www/html/index.html << EOL
              <!DOCTYPE html>
              <html>
              <head>
                  <title>Instance ${count.index + 1}</title>
                  <style>
                      body { font-family: Arial, sans-serif; text-align: center; margin: 50px; }
                      .container { background: #f0f0f0; padding: 20px; border-radius: 10px; }
                  </style>
              </head>
              <body>
                  <div class="container">
                      <h1>Hello from Instance ${count.index + 1}</h1>
                      <p>Server: $(hostname)</p>
                      <p>IP: $(hostname -I)</p>
                      <p>Date: $(date)</p>
                  </div>
              </body>
              </html>
              EOL

              # Configurar nginx
              systemctl enable nginx
              systemctl start nginx

              # Verificar que nginx está corriendo
              systemctl status nginx

              echo "User data script completed successfully"
              EOF

  tags = {
    Terraform = "true"
    Environment = "dev"
    Name = "MyInstance-${count.index}"
  }
}

resource "aws_security_group" "elb_sg" {
  name        = "elb-sg"
  description = "Allow HTTP traffic from the internet"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description     = "HTTPS from ELB"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "elb-sg"
    Terraform = "true"
    Environment = "dev"
  }
}

resource "aws_elb" "my_elb" {
  name               = "my-classic-elb"
  security_groups    = [aws_security_group.elb_sg.id]
  subnets            = module.vpc.public_subnets
  cross_zone_load_balancing = true

  listener {
    instance_port     = 80
    instance_protocol = "http"
    lb_port           = 80
    lb_protocol       = "http"
  }

  health_check {
    target              = "HTTP:80/"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }

  instances = aws_instance.my_instances[*].id

  idle_timeout                = 60
  connection_draining         = true
  connection_draining_timeout = 400

  tags = {
    Name = "my-classic-elb"
    Terraform = "true"
    Environment = "dev"
  }
}

data "aws_elb" "my_elb_state" {
  name = aws_elb.my_elb.name
  depends_on = [aws_elb.my_elb]
}

output "elb_dns_name" {
  description = "DNS name of the Classic ELB (use this to connect)"
  value       = aws_elb.my_elb.dns_name
}
