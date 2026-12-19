# Variable values for the Stage 1 rehearsal against the AWS Emulator.
#
#   terraform apply -var-file=emulator.tfvars
#
# This is the only thing that flips the provider onto the local endpoints. The
# other two values are placeholders: the emulator never sends mail and never
# sees a GitHub token, but both variables are required, so they need some value.

use_emulator = true

budget_notification_email = "rehearsal@example.com"
github_repo               = "example/project-bedrock"

# Empty on purpose. The access entries are driven by this list, and there is no
# real IAM identity to grant cluster-admin to during a rehearsal.
cluster_admin_principal_arns = []
