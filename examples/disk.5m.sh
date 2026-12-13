#!/bin/bash
# Free disk space. Copy to ~/.config/headroom/plugins and chmod +x.
free=$(df -h / | awk 'NR==2 {print $4}')
used=$(df / | awk 'NR==2 {print $5}')
echo "$free | sfimage=internaldrive"
echo "---"
echo "Free: $free  ·  Used: $used"
echo "Storage settings | href=x-apple.systempreferences:com.apple.settings.Storage"
echo "Details"
echo "--$(df -h / | awk 'NR==2 {print "Size " $2 ", used " $3}')"
