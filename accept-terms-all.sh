# US
az vm image terms accept --publisher redhat --offer rh-opp-worker --plan rh-opp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat --offer rh-ocp-worker --plan rh-ocp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat --offer rh-oke-worker --plan rh-oke-worker --query "{accepted: accepted}" -o yaml

# EMEA
az vm image terms accept --publisher redhat-limited --offer rh-opp-worker --plan rh-opp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat-limited --offer rh-ocp-worker --plan rh-ocp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat-limited --offer rh-oke-worker --plan rh-oke-worker --query "{accepted: accepted}" -o yaml