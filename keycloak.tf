# SPDX-FileCopyrightText: Magenta ApS
#
# SPDX-License-Identifier: MPL-2.0
terraform {
  backend "pg" {}
  required_providers {
    keycloak = {
      source  = "keycloak/keycloak"
      version = "5.7.0"
    }
  }
}

variable "keycloak_admin_client_id" {
  type        = string
  description = ""
  default     = "admin-cli"
}

variable "keycloak_admin_username" {
  type        = string
  description = ""
  default     = "admin"
}

variable "keycloak_admin_password" {
  type        = string
  description = ""
}

variable "keycloak_url" {
  type        = string
  description = ""
  default     = "http://localhost:8081"
}

variable "keycloak_realm_display_name" {
  type        = string
  description = ""
}

variable "keycloak_mo_client_redirect_uri" {
  type        = list(string)
  description = ""
}

variable "keycloak_mo_client_web_origin" {
  type        = list(string)
  description = ""
}

variable "keycloak_realm_users" {
  type = list(object({
    username  = string
    password  = string
    firstname = string
    lastname  = string
    email     = string
    uuid      = optional(string, null)
    roles     = list(string)
    enabled   = bool
  }))
  description = ""
}

variable "keycloak_idp_enable" {
  type        = bool
  description = ""
  default     = false
}

# NOT IMPLEMENTED
variable "keycloak_idp_encryption_key" {
  type        = string
  description = ""
  default     = ""
}

variable "keycloak_idp_signing_certificate" {
  type        = string
  description = ""
}

variable "keycloak_idp_signed_requests" {
  type        = bool
  description = ""
}

variable "keycloak_idp_name_id_policy_format" {
  type        = string
  description = ""
}

variable "keycloak_idp_entity_id" {
  type        = string
  description = ""
}

variable "keycloak_idp_logout_service_url" {
  type        = string
  description = ""
}

variable "keycloak_idp_signon_service_url" {
  type        = string
  description = ""
}

variable "keycloak_idp_clock_skew" {
  type        = string
  description = ""
}

variable "keycloak_realm_rsa_private_key" {
  type        = string
  description = "Private RSA Key encoded in PEM format."
  sensitive   = true
}

variable "keycloak_realm_rsa_certificate" {
  type        = string
  description = "X509 Certificate encoded in PEM format."
}

variable "keycloak_ssl_required_mo" {
  type        = string
  description = ""
  default     = "all"
}

variable "keycloak_mo_token_lifespan" {
  type        = number
  description = ""
}

provider "keycloak" {
  client_id      = var.keycloak_admin_client_id
  username       = var.keycloak_admin_username
  password       = var.keycloak_admin_password
  url            = var.keycloak_url
  base_path      = "/auth"
  # The default 15s is too short under load: Keycloak commits after the client times out, drifting state.
  client_timeout = 60
}

# Realms
resource "keycloak_realm" "mo" {
  realm        = "mo"
  enabled      = true
  display_name = var.keycloak_realm_display_name
  ssl_required = var.keycloak_ssl_required_mo

  internationalization {
    supported_locales = [
      "en",
    ]
    default_locale = "en"
  }
}

# Keycloak's default roles let users edit their own attributes, including `roles`
resource "keycloak_default_roles" "mo" {
  realm_id      = keycloak_realm.mo.id
  default_roles = []
}

resource "keycloak_realm_keystore_rsa" "custom" {
  count = var.keycloak_realm_rsa_private_key != null && var.keycloak_realm_rsa_certificate != null ? 1 : 0

  name     = "custom"
  realm_id = keycloak_realm.mo.id

  private_key = var.keycloak_realm_rsa_private_key
  certificate = var.keycloak_realm_rsa_certificate

  # Higher priority than the auto-generated "rsa-generated" key (priority 100).
  priority = 1000
}

# Clients

resource "keycloak_openid_client" "mo_frontend" {
  realm_id  = keycloak_realm.mo.id
  client_id = "mo-frontend"
  enabled   = true

  name                         = "OS2mo Frontend"
  access_type                  = "PUBLIC"
  standard_flow_enabled        = true
  direct_access_grants_enabled = true
  access_token_lifespan        = var.keycloak_mo_token_lifespan

  valid_redirect_uris = var.keycloak_mo_client_redirect_uri
  web_origins         = var.keycloak_mo_client_web_origin
  authentication_flow_binding_overrides {
    browser_id = var.keycloak_idp_enable ? keycloak_authentication_flow.mo_idp_browser_flow.id : ""
  }
}

resource "keycloak_openid_user_attribute_protocol_mapper" "mo_client_uuid_mapper" {
  realm_id  = keycloak_realm.mo.id
  client_id = keycloak_openid_client.mo_frontend.id
  name      = "uuid-mapper"

  user_attribute = "object-guid"
  claim_name     = "uuid"
}

resource "keycloak_openid_user_attribute_protocol_mapper" "mo_client_roles_mapper" {
  realm_id  = keycloak_realm.mo.id
  client_id = keycloak_openid_client.mo_frontend.id
  name      = "roles-mapper"

  user_attribute = "roles"
  claim_name     = "roles"
  multivalued    = true
}

# User profile
# Keycloak 24+ always enables the declarative user profile. Attributes that are
# not declared here are "unmanaged" and, on realms created by Keycloak 24+,
# silently dropped. The token mappers above depend on `object-guid` and `roles`.
# email, firstName and lastName are deliberately not required: SAML assertions
# from the IdP do not carry them, and requiring them would make the
# VERIFY_PROFILE required action prompt users on login.
resource "keycloak_realm_user_profile" "mo" {
  realm_id                   = keycloak_realm.mo.id
  unmanaged_attribute_policy = "DISABLED"

  # Keycloak's default username validators (min length 3, prohibited
  # characters) are omitted, as Keycloak <24 did not validate usernames and
  # usernames from the IdP are outside our control.
  attribute {
    name         = "username"
    display_name = "$${username}"
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
    validator {
      name   = "length"
      config = { min = 1, max = 255 }
    }
  }

  attribute {
    name         = "email"
    display_name = "$${email}"
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
    validator {
      name = "email"
    }
    validator {
      name   = "length"
      config = { max = 255 }
    }
  }

  attribute {
    name         = "firstName"
    display_name = "$${firstName}"
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
    validator {
      name   = "length"
      config = { max = 255 }
    }
  }

  attribute {
    name         = "lastName"
    display_name = "$${lastName}"
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
    validator {
      name   = "length"
      config = { max = 255 }
    }
  }

  # Only admins (Terraform and IdP mappers) may set these, never the user.
  attribute {
    name = "object-guid"
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
  }

  attribute {
    name         = "roles"
    multi_valued = true
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
  }
}

# Users
resource "keycloak_user" "mo_user" {
  realm_id = keycloak_realm.mo.id
  username = each.value.username
  enabled  = each.value.enabled

  email      = each.value.email
  first_name = each.value.firstname
  last_name  = each.value.lastname

  initial_password {
    value = each.value.password
  }

  attributes = {
    object-guid = each.value.uuid
    # > A map representing attributes for the user. In order to add multivalue
    # > attributes, use `##` to seperate the values.
    # https://github.com/keycloak/terraform-provider-keycloak/blob/v5.7.0/docs/resources/user.md
    roles = join("##", each.value.roles)
  }

  for_each = { for user in var.keycloak_realm_users : user.username => user }

  depends_on = [keycloak_realm_user_profile.mo]
}

# Login flow
resource "keycloak_authentication_flow" "mo_login_flow" {
  realm_id = keycloak_realm.mo.id
  alias    = "mo-login-flow"
}

resource "keycloak_authentication_execution" "mo_create_user" {
  realm_id          = keycloak_realm.mo.id
  parent_flow_alias = keycloak_authentication_flow.mo_login_flow.alias
  authenticator     = "idp-create-user-if-unique"
  requirement       = "REQUIRED"
}

# Browser flow
resource "keycloak_authentication_flow" "mo_idp_browser_flow" {
  realm_id = keycloak_realm.mo.id
  alias    = "mo-idp-browser-flow"
}

resource "keycloak_authentication_execution" "mo_idp_browser_flow_cookie" {
  realm_id          = keycloak_realm.mo.id
  parent_flow_alias = keycloak_authentication_flow.mo_idp_browser_flow.alias
  authenticator     = "auth-cookie"
  requirement       = "ALTERNATIVE"
}

resource "keycloak_authentication_execution" "mo_idp_browser_flow_idp_redirector" {
  realm_id          = keycloak_realm.mo.id
  parent_flow_alias = keycloak_authentication_flow.mo_idp_browser_flow.alias
  authenticator     = "identity-provider-redirector"
  requirement       = "ALTERNATIVE"
  # Use depends_on to control ordering of executions
  # We should always check for cookie before initiating login
  depends_on = [
    keycloak_authentication_execution.mo_idp_browser_flow_cookie
  ]
}

resource "keycloak_authentication_execution_config" "config" {
  realm_id     = keycloak_realm.mo.id
  execution_id = keycloak_authentication_execution.mo_idp_browser_flow_idp_redirector.id
  alias        = "saml"
  config = {
    defaultProvider = "saml"
  }
}

# IdP broker
resource "keycloak_saml_identity_provider" "adfs" {
  count = var.keycloak_idp_enable == true ? 1 : 0
  realm = keycloak_realm.mo.id
  # Part of the metadata URL. Metadata needs to be reimported if changed.
  alias   = "saml"
  enabled = var.keycloak_idp_enable
  # Always force reimport of users to get updated groups for RBAC
  sync_mode = "FORCE"

  # TODO: encryption key?
  validate_signature    = true
  signing_certificate   = var.keycloak_idp_signing_certificate
  name_id_policy_format = var.keycloak_idp_name_id_policy_format
  principal_type        = "SUBJECT"

  first_broker_login_flow_alias = keycloak_authentication_flow.mo_login_flow.alias

  post_binding_response      = true
  post_binding_authn_request = true
  entity_id                  = var.keycloak_idp_entity_id
  single_sign_on_service_url = var.keycloak_idp_signon_service_url
  single_logout_service_url  = var.keycloak_idp_logout_service_url

  want_authn_requests_signed = var.keycloak_idp_signed_requests
  signature_algorithm        = var.keycloak_idp_signed_requests == true ? "RSA_SHA256" : null

  extra_config = {
    allowedClockSkew = var.keycloak_idp_clock_skew
  }
}

# IdP attribute mappers
resource "keycloak_custom_identity_provider_mapper" "adfs_roles_mapper" {
  count                    = var.keycloak_idp_enable == true ? 1 : 0
  realm                    = keycloak_realm.mo.id
  name                     = "roles-mapper"
  identity_provider_alias  = keycloak_saml_identity_provider.adfs[0].alias
  identity_provider_mapper = "saml-user-attribute-idp-mapper"

  # extra_config with syncMode is required in Keycloak 10+
  extra_config = {
    syncMode         = "INHERIT"
    "attribute.name" = "http://schemas.xmlsoap.org/claims/Group"
    "user.attribute" = "roles"
  }
}

resource "keycloak_custom_identity_provider_mapper" "adfs_object_guid_mapper" {
  count                    = var.keycloak_idp_enable == true ? 1 : 0
  realm                    = keycloak_realm.mo.id
  name                     = "guid-mapper"
  identity_provider_alias  = keycloak_saml_identity_provider.adfs[0].alias
  identity_provider_mapper = "saml-user-attribute-idp-mapper"

  extra_config = {
    syncMode         = "INHERIT"
    "attribute.name" = "object-guid"
    "user.attribute" = "object-guid"
  }
}
