defmodule Atlas.MCP.ToolScopes do
  @moduledoc """
  The scopes each Atlas MCP tool requires, for every session.

  `Atlas.MCP.Server` lists and dispatches a tool only when the caller holds all
  of its scopes, whatever client, tool group or workflow the call comes from. A
  tool that is missing here is refused, so adding a tool means deciding who may
  use it. Tool groups, personal-connection rules and approvals narrow access
  further; they never replace a scope. An MCP prompt requires what the tool of the
  same name requires.

  Scopes follow the area whose data the tool returns or changes, as the dashboard
  and the native API do. `Atlas.Orbit.ToolPolicy` may require more, because its
  scopes set who can read a shared thread.
  """

  alias Atlas.Automations.Interfaces

  # Any signed-in Atlas user, including one without a role.
  @signed_in [
    # Shared with every teammate by design: tasks, people and the moodboard.
    ~w(
      list_tasks create_task update_task complete_task delete_task list_people add_moodboard_comment
      create_moodboard_resource delete_moodboard_comment delete_moodboard_resource
      get_moodboard_resource list_moodboard_resources search_moodboard_resources
      suggest_moodboard_resource update_moodboard_resource
    ),
    # The caller's own record. The domain functions only touch the caller's rows.
    ~w(
      get_my_profile update_my_profile get_my_business_profile update_my_business_profile
      get_time_off_calendar get_time_off_overview report_holiday update_holiday cancel_holiday
      list_coding_repositories update_coding_repository_settings list_llm_provider_connections
      connect_claude_provider start_chatgpt_provider_login poll_chatgpt_provider_login
      cancel_chatgpt_provider_login disconnect_llm_provider manage_account_connections
      send_test_push_notification
    ),
    # The caller's own upstream login decides what these can do.
    ~w(
      search_my_gmail get_my_gmail_message get_my_gmail_draft create_my_gmail_draft
      update_my_gmail_draft send_my_gmail_draft search_my_slack read_my_slack_conversation
      download_my_slack_file post_my_slack_message get_mcp_connection_status ovh_list_support_tickets
      ovh_get_support_ticket ovh_create_support_ticket ovh_reply_support_ticket ovh_close_support_ticket
      ovh_set_server_display_name cloudflare_list_account_tokens cloudflare_grant_token_zone_dns_edit
    ),
    # tuist-ops requires an engineering tailnet role, and the caller approves each call.
    ~w(
      request_cluster_elevation request_host_ssh
    ),
    # Public web pages.
    ~w(
      search_web browse_url
    )
  ]

  @scoped [
    {["accounts:read"], ~w(
      get_account get_account_feature_usage get_event get_feature_interest get_nudge_analytics_status
      get_poc get_sales_nudge get_sales_pipeline list_account_contacts list_account_events list_account_feature_interests
      list_account_feature_usage list_account_incident_contacts list_account_nudges
      list_account_service_levels list_account_terms list_accounts list_feature_interests list_pocs
      list_upcoming_renewals
    )},
    {["accounts:read", "finance:read"], ~w(get_shadow_obligations)},
    {["accounts:read", "gtm:read"], ~w(
      search_atlas
    )},
    {["accounts:write"], ~w(
      add_poc_scope_feature add_poc_timeline_entry capture_account_context claim_nudge create_account create_account_note
      create_account_term create_contact create_feature_interest create_poc delete_account_term
      delete_poc delete_poc_timeline_entry dismiss_nudge mark_account_not_account publish_poc
      record_feature_interest release_nudge remove_poc_scope_feature send_nudge set_poc_context
      unpublish_poc update_account update_account_term update_contact
      update_feature_interest_account_context update_poc update_poc_timeline_entry
    )},
    {["admin:read"], ~w(get_domain_security list_domain_security)},
    {["admin:read", "admin:write"], ~w(save_domain_security scan_domain_security watch_domain_brand)},
    {["admin:read", "audit:read"], ~w(
      get_audit_activity list_audit_activities
    )},
    {["admin:read", "accounts:read", "support:read"], ~w(
      preview_unfinished_inbox_emails
    )},
    {["admin:read", "briefs:read"], ~w(
      get_brief list_briefs
    )},
    {["admin:read", "briefs:write"], ~w(
      act_on_brief_item generate_leadership_brief
    )},
    {["admin:read", "engineering:read"], ~w(
      list_cross_domain_claims
    )},
    {["admin:read", "engineering:write"], ~w(
      create_cross_domain_claim
    )},
    {["admin:read", "letters:read"], ~w(
      list_account_letters
    )},
    {["admin:read", "letters:write"], ~w(
      check_letter_delivery confirm_tax_certificate_delivery create_letter_document_upload
      finalize_letter_document_upload request_tax_certificate_letter upload_postal_letter
    )},
    {["admin:read", "licenses:read"], ~w(
      list_licenses
    )},
    {["admin:read", "licenses:write"], ~w(
      check_out_air_gapped_license create_license extend_license
    )},
    {["admin:write"], ~w(
      add_public_holiday assign_time_off_location create_mcp_server create_time_off_location
      delete_mcp_server import_public_holidays remove_public_holiday sync_acquisition_data
      sync_public_holidays
    )},
    {["assets:read"], ~w(
      get_asset get_asset_book_value get_data_center get_financing list_asset_assignments
      list_asset_events list_asset_financings list_assets list_data_centers list_financings
      manage_label_session
    )},
    {["assets:write"], ~w(
      assign_asset attach_document_to_financing create_asset create_data_center create_financing
      decommission_data_center delete_asset delete_data_center delete_financing
      detach_document_from_financing dispose_asset edit_asset_metadata edit_data_center
      edit_financing_metadata edit_financing_payment_decomposition exercise_purchase_option
      import_financing_schedule install_asset_in_data_center mark_asset_in_repair mark_asset_lost
      mark_asset_repaired mark_asset_returned_to_lessor mark_financing_paid_off match_financing_payment
      place_asset_in_service record_asset_incident record_asset_note record_asset_repair
      record_asset_warranty_extension recover_asset retire_asset return_asset return_financing
      set_financing_accounting_treatment set_financing_lines terminate_financing
    )},
    {["contracts:read"], ~w(
      get_contract_template list_contract_templates
    )},
    {["accounts:read", "contracts:write"], ~w(
      generate_enterprise_contract
    )},
    {["documents:read"], ~w(
      get_document get_document_download_url list_documents search_documents
    )},
    {["documents:write"], ~w(
      create_document_upload finalize_document_upload save_my_gmail_attachment
    )},
    {["documents:write", "finance:read"], ~w(
      ovh_save_invoice
    )},
    {["engineering:read"], ~w(
      get_domain_error_dsn get_engineering_domain get_engineering_project get_error_event_contexts
      get_error_issue get_postmortem get_postmortem_action_item get_project_error_dsn get_spec
      list_engineering_domains list_engineering_projects list_error_alert_rules list_error_issues
      list_postmortem_action_items list_postmortems list_product_traces list_spec_comments list_specs
      preview_error_alert_rule
    )},
    {["engineering:write"], ~w(
      add_spec_comment create_engineering_domain create_engineering_project create_postmortem
      create_postmortem_action_item create_spec delete_engineering_domain delete_engineering_project
      delete_error_alert_rule delete_postmortem delete_postmortem_action_item delete_spec
      delete_spec_comment ignore_error_issue link_project_domain link_project_repository
      request_spec_review resolve_error_issue rotate_domain_error_dsn rotate_project_error_dsn
      save_error_alert_rule unlink_project_domain unlink_project_repository update_engineering_domain
      update_engineering_project update_postmortem update_postmortem_action_item update_spec
      update_spec_comment
    )},
    {["feature_flags:read"], ~w(
      evaluate_tuist_feature_flags get_tuist_account get_tuist_account_plan get_tuist_feature_flag
      get_tuist_runner_billing get_tuist_runner_concurrency_limits list_tuist_feature_flags
    )},
    {["feature_flags:write"], ~w(
      activate_tuist_runner_prepaid_pool lift_tuist_runner_image_line_hold resume_tuist_kura_rollout
      rollback_tuist_runner_image_line top_up_tuist_runner_prepaid_pool update_tuist_account_plan
      update_tuist_feature_flag update_tuist_runner_concurrency_limits update_tuist_runner_trial
    )},
    {["finance:read"], ~w(
      finance_get_transaction finance_list_transaction_attachments get_finance_expense_history
      get_finance_expense_reconciliation get_finance_overview get_monthly_invoice_totals
      list_account_invoices list_finance_accounts list_finance_categories list_finance_invoices
      list_finance_transactions list_invoices ovh_list_invoices
    )},
    {["finance:write"], ~w(
      categorize_finance_transaction create_manual_finance_invoice create_stripe_draft_invoice
      delete_account_invoice delete_manual_finance_invoice edit_stripe_draft_invoice
      finance_add_transaction_attachment finance_create_transfer_request finance_create_wise_transfer
      finance_delete_transaction_attachment finance_request_mercury_payment
      finance_update_mercury_transaction mark_stripe_invoice_paid update_account_invoice
      update_manual_finance_invoice
    )},
    {["gtm:read"], ~w(
      get_acquisition_collection_status get_blog_post_idea get_email_audience get_gtm_opportunity
      get_outreach_contact get_outreach_next_step get_outreach_results get_social_channel_idea
      get_social_post_revision list_blog_post_ideas list_email_audiences list_email_subscribers
      list_gtm_advocates list_gtm_opportunities list_gtm_research_topics list_outreach_candidates
      list_outreach_contacts list_social_channel_ideas list_social_post_performance
      list_social_post_revisions list_social_publications
    )},
    {["gtm:write"], ~w(
      add_email_audience_subscriber cancel_social_publication complete_outreach_next_step
      convert_gtm_opportunity create_blog_post_idea create_blog_post_idea_comment create_email_audience
      create_email_subscriber create_social_channel_idea create_social_media_upload
      create_social_post_revision delete_email_audience delete_social_channel_idea
      delete_social_post_revision dismiss_outreach_next_step enrich_gtm_opportunity_contacts
      enroll_outreach_candidate enroll_outreach_contact finalize_social_media_upload
      generate_outreach_next_step notify_gtm_opportunity prepare_gtm_opportunity_outreach
      record_outreach_event reject_outreach_candidate review_gtm_opportunity run_gtm_signal_search
      save_social_publication search_apollo_outreach send_account_email send_email_broadcast sync_social_posts
      unsubscribe_email_audience_subscriber update_email_subscriber update_social_channel_idea
      update_social_post_revision
    )},
    {["assets:read", "insurance:read"], ~w(
      get_insurance_policy list_insurance_policies
    )},
    {["assets:write", "insurance:write"], ~w(
      activate_insurance_policy add_asset_to_insurance attach_document_to_insurance_claim
      attach_document_to_insurance_policy cancel_insurance_policy create_insurance_policy
      delete_insurance_policy detach_document_from_insurance_claim detach_document_from_insurance_policy
      edit_insurance_member edit_insurance_policy expire_insurance_policy link_asset_to_insurance_claim
      record_insurance_claim remove_asset_from_insurance unlink_asset_from_insurance_claim
      update_insurance_claim
    )},
    {["notes:read"], ~w(
      get_note list_notes recall_memory search_notes
    )},
    {["notes:write"], ~w(
      create_note save_memory update_note
    )},
    {["support:read"], ~w(
      get_sent_email get_support_thread list_email_inbox list_email_outbox list_support_threads
    )},
    {["support:write"], ~w(
      add_support_thread_note reply_to_support_thread update_support_thread
    )},
    {["time_off_approvals:write"], ~w(
      review_holiday
    )},
    # Production Tuist data read through Atlas's service identity, which the Tuist
    # server cannot attribute to a person. Raw SQL rows can include credentials, so
    # these have their own scope, which the Member role leaves out.
    {["tuist_data:read"], ~w(
      describe_tuist_clickhouse_table describe_tuist_postgres_table get_tuist_acquisition_funnel
      get_tuist_activation_timeline get_tuist_kura_rollout get_tuist_mcp_analytics
      get_tuist_runner_image_rollout get_web_journeys get_web_traffic list_tuist_clickhouse_tables
      list_tuist_postgres_tables query_tuist_clickhouse query_tuist_postgres
    )}
  ]

  @automation for {action, scope} <- [read: "automation:read", write: "automation:write"],
                  tool <- Interfaces.tools(action),
                  do: {tool.name(), [scope]}

  @scopes Map.new(
            for({scopes, names} <- @scoped, name <- names, do: {name, scopes}) ++
              for(names <- @signed_in, name <- names, do: {name, []}) ++ @automation
          )

  @doc "Tool names mapped to the scopes they require. An empty list admits any signed-in user."
  def all, do: @scopes

  @doc "The scopes a tool requires, or `:error` for a tool nobody classified."
  def fetch(name) when is_binary(name), do: Map.fetch(@scopes, name)
end
