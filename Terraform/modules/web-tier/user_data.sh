#!/bin/bash
################################################
# Author: Luis Ramirez
# Web Server Bootstrap Script
# Installs web application and dependencies
################################################

# Amazon Linux 2023 (dnf). AL2 / yum reached end of life on 2026-06-30.
dnf update -y

# Apache + PHP 8 (php-fpm is wired into httpd by the AL2023 packages).
# The Redis PHP extension is not in the AL2023 repos - build it with
# "pecl install redis" (needs php-devel, php-pear, gcc) in your AMI if sessions use Redis.
dnf install -y httpd php php-fpm php-mysqlnd

# CloudWatch agent is packaged in the AL2023 repos
dnf install -y amazon-cloudwatch-agent

# Configure application
cat > /var/www/html/health <<EOF
OK
EOF

# Start services
systemctl enable httpd
systemctl start httpd

# Configure CloudWatch logs
cat > /opt/aws/amazon-cloudwatch-agent/etc/config.json <<EOF
{
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/var/log/httpd/access_log",
            "log_group_name": "/aws/ec2/${environment}/httpd/access",
            "log_stream_name": "{instance_id}"
          },
          {
            "file_path": "/var/log/httpd/error_log",
            "log_group_name": "/aws/ec2/${environment}/httpd/error",
            "log_stream_name": "{instance_id}"
          }
        ]
      }
    }
  }
}
EOF

# Start CloudWatch agent
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/config.json \
  -s

# Application deployment would happen here
# In production: pull from S3, CodeDeploy, etc.
