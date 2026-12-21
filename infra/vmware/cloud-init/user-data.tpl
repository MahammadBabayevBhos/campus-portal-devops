#cloud-config
hostname: {{HOSTNAME}}
fqdn: {{HOSTNAME}}.campus.lab
manage_etc_hosts: true
ssh_pwauth: false
disable_root: true
users:
  - name: devops
    groups: [sudo]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: true
    ssh_authorized_keys:
      - {{SSH_PUBLIC_KEY}}
growpart:
  mode: auto
  devices: ["/"]
# Packages are handled by Ansible; skip the first-boot apt run.
package_update: false
package_upgrade: false
