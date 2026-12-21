version: 2
ethernets:
  eth0:
    match:
      macaddress: "{{MAC}}"
    set-name: eth0
    dhcp4: false
    addresses: [{{IP}}/24]
    routes:
      - to: default
        via: {{GATEWAY}}
    nameservers:
      addresses: [{{GATEWAY}}]
