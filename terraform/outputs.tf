# Outputs: whatever you need to reach and use your servers (the public address, the private addresses, the two URLs...).

output "web_public_ip" {
  value = aws_instance.web.public_ip
}

output "web_private_ip" {
  value = aws_instance.web.private_ip
}

output "worker_private_ip" {
  value = aws_instance.worker.private_ip
}

output "data_private_ip" {
  value = aws_instance.data.private_ip
}
