# The three servers. Tag Name them web-server, worker-server and data-server so the whole class talks about the same machines.
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/noble/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "web" {
  ami                         = data.aws_ssm_parameter.ubuntu_ami.value
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.web.id]
  associate_public_ip_address = true
  key_name                    = aws_key_pair.votingapp.key_name

  metadata_options {
    http_tokens = "required"
  }

  tags = {
    Name = "web-server"
  }
}

resource "aws_instance" "worker" {
  ami                         = data.aws_ssm_parameter.ubuntu_ami.value
  instance_type               = "t3.small"
  subnet_id                   = aws_subnet.worker.id
  vpc_security_group_ids      = [aws_security_group.worker.id]
  associate_public_ip_address = false
  key_name                    = aws_key_pair.votingapp.key_name

  metadata_options {
    http_tokens = "required"
  }

  tags = {
    Name = "worker-server"
  }
}

resource "aws_instance" "data" {
  ami                         = data.aws_ssm_parameter.ubuntu_ami.value
  instance_type               = "t3.medium"
  subnet_id                   = aws_subnet.data.id
  vpc_security_group_ids      = [aws_security_group.data.id]
  associate_public_ip_address = false
  key_name                    = aws_key_pair.votingapp.key_name

  metadata_options {
    http_tokens = "required"
  }

  tags = {
    Name = "data-server"
  }
}