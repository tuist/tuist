defmodule AtlasWeb.EventScopes do
  @moduledoc """
  The scope each dashboard LiveView event requires.

  A page's live session checks who may open it, which for most pages is a read
  scope or only a signed-in user. `AtlasWeb.LayoutLive` attaches `attach/1` to
  every dashboard page, so each event is checked here before the page handles it.
  An event that is missing here is refused, so adding one means deciding who may
  send it. `AtlasWeb.EventScopesTest` fails when a page handles an event that is
  not listed.

  Events are grouped per page under:

    * a write scope, or a list of scopes that are all required, for events that change
      shared data or send something;
    * `:signed_in`, for writes any Atlas user may make: their own records, and the
      tasks and moodboard every teammate shares. The domain checks ownership;
    * `:view`, for events that only change what this page shows.

  A name ending in `*` matches by prefix.
  """

  use Gettext, backend: AtlasWeb.Gettext

  import Phoenix.LiveView

  alias Atlas.Users
  alias AtlasWeb.Admin.AuditLive
  alias AtlasWeb.Admin.DomainSecurityLive
  alias AtlasWeb.Admin.InferenceLive
  alias AtlasWeb.Admin.InferenceProfileLive
  alias AtlasWeb.Admin.InferenceProvidersLive
  alias AtlasWeb.Admin.InferenceTokenLive
  alias AtlasWeb.Admin.MemoryLive
  alias AtlasWeb.Admin.RolesLive
  alias AtlasWeb.Admin.UsersLive
  alias AtlasWeb.DomainLive.Index
  alias AtlasWeb.DomainLive.Show
  alias AtlasWeb.POCLive.Form

  @events %{
    AtlasWeb.AccountLive => %{
      "accounts:write" => ~w(
        refresh_overview_summary save_account delete_account mark_not_account save_contact delete_contact
        add_handle remove_handle save_outcome save_outcome_review achieve_outcome generate_outcome_proposals
        approve_outcome_proposal reject_outcome_proposal claim_nudge send_nudge retry_nudge release_nudge
        dismiss_nudge add_note record_feature_interest save_feature_interest_notes screenshot_pasted
        screenshots_pasted draft_from_screenshots save_term delete_term
      ),
      "letters:write" => ~w(send_tax_certificate_request upload_signed_tax_certificate_request),
      :view => ~w(
        close_tax_certificate_request_modal validate_signed_tax_certificate_upload
        close_signed_tax_certificate_upload_modal select_account_slack_channel open_new_contact_modal
        open_edit_contact_modal close_contact_modal open_new_outcome_modal close_outcome_modal
        open_outcome_review_modal close_outcome_review_modal open_dismiss_nudge_modal close_dismiss_nudge_modal
        open_outcome_proposal_modal close_outcome_proposal_modal open_feature_interest_modal
        close_feature_interest_modal open_feature_interest_notes_modal close_feature_interest_notes_modal
        remove_staged_screenshot clear_staged_screenshots close_edit_billing_modal open_new_term_modal
        open_edit_term_modal renew_term close_term_modal close_edit_account_modal
      )
    },
    AtlasWeb.AccountsLive => %{
      "accounts:write" => ~w(create_account),
      :view => ~w(search validate_account close_new_account_modal add_filter update_filter)
    },
    AtlasWeb.AcquisitionLive => %{
      :view => ~w(range_changed select_widget search_table add_filter update_filter)
    },
    AuditLive => %{:view => ~w(search add_filter update_filter)},
    DomainSecurityLive => %{
      "admin:write" => ~w(save watch scan),
      :view => ~w(validate close_monitor_modal close_watch_modal search add_filter update_filter)
    },
    InferenceLive => %{
      "inference:write" => ~w(create_profile),
      :view => ~w(
        validate_profile profile_provider_changed open_new_profile close_new_profile search add_filter update_filter
      )
    },
    InferenceProfileLive => %{
      "inference:write" => ~w(update_profile toggle_profile set_atlas_role create_token),
      :view => ~w(
        usage_period_changed validate_profile profile_provider_changed open_edit_profile open_new_token
        dismiss_generated_token close_edit_profile close_new_token
      )
    },
    InferenceProvidersLive => %{
      "inference:write" => ~w(create_provider),
      :view => ~w(validate_provider open_new_provider close_new_provider)
    },
    InferenceTokenLive => %{
      "inference:write" => ~w(revoke_token),
      :view => ~w(usage_period_changed close_revoke_token)
    },
    MemoryLive => %{
      "admin:write" => ~w(save_node forget_node restore_node save_bulletin),
      :view => ~w(search add_filter update_filter)
    },
    RolesLive => %{
      "admin:write" => ~w(save delete),
      :view => ~w(validate toggle_scope close_delete_role_modal)
    },
    UsersLive => %{
      "admin:write" => ~w(save_user_roles delete_user),
      :view => ~w(close-manage-roles-modal-* close-delete-user-modal-*)
    },
    AtlasWeb.AnalyticsLive => %{:view => ~w(retry select_widget range_changed)},
    AtlasWeb.ApprovalsLive => %{:signed_in => ~w(decide_tool_approval)},
    AtlasWeb.AutomationLive => %{
      "automation:write" => ~w(save run decide control toggle),
      :view => ~w(
        search_table add_filter update_filter inspect_type close_type_contract type_contract_open_changed
        select_analytics_metric select_analytics_period analytics_period_changed retry_analytics open_editor
        close_editor editor_open_changed change open_run close_run run_open_changed review close_review
        review_open_changed
      )
    },
    AtlasWeb.CodingSettingsLive => %{:signed_in => ~w(save), :view => ~w(change refresh)},
    AtlasWeb.ConnectionsLive => %{:signed_in => ~w(disconnect)},
    AtlasWeb.DataCenterShowLive => %{
      "assets:write" => ~w(save_edit_data_center),
      :view => ~w(
        validate_edit_data_center close_edit_data_center_modal edit_data_center_modal_open_changed
      )
    },
    AtlasWeb.DataCentersLive => %{
      "assets:write" => ~w(create_data_center),
      :view => ~w(validate_new_data_center close_new_data_center_modal new_data_center_modal_open_changed)
    },
    AtlasWeb.DocumentsLive => %{
      "documents:write" => ~w(upload_document),
      :view => ~w(validate_upload search add_filter update_filter)
    },
    Index => %{
      "engineering:write" => ~w(save),
      :view => ~w(close_new_domain validate)
    },
    Show => %{
      "engineering:write" => ~w(save rotate_domain_error_key delete_domain),
      :view => ~w(validate close_delete_domain)
    },
    AtlasWeb.EmailMailboxLive => %{:view => ~w(search add_filter update_filter)},
    AtlasWeb.ErrorsLive.Index => %{
      "engineering:write" => ~w(resolve_issue unresolve_issue),
      :view => ~w(search add_filter update_filter errors_period_changed)
    },
    AtlasWeb.ErrorsLive.Show => %{
      "engineering:write" => ~w(resolve unresolve ignore),
      :view => ~w(occurrences_period_changed)
    },
    AtlasWeb.FeatureInterestsLive => %{
      "accounts:write" => ~w(create_feature_interest save_feature_interest_context),
      :view => ~w(
        close_new_feature_interest_modal open_feature_interest_context_modal close_feature_interest_context_modal
      )
    },
    AtlasWeb.FinanceLive => %{
      :view => ~w(
        search select_overview_widget runway_period_changed add_filter update_filter transactions_period_changed
      )
    },
    AtlasWeb.FinanceVendorLive => %{
      :view => ~w(vendors_period_changed select_chart search_expenses add_filter update_filter)
    },
    AtlasWeb.FinancingShowLive => %{
      "assets:write" => ~w(attach_document detach_document),
      :view => ~w(
        search_financing_documents select_financing_document close_attach_document_modal
        attach_document_modal_open_changed
      )
    },
    AtlasWeb.FinancingsLive => %{
      "assets:write" => ~w(create_financing),
      :view => ~w(validate_new_financing close_new_financing_modal new_financing_modal_open_changed)
    },
    AtlasWeb.GTMEmailLive => %{
      "gtm:write" => ~w(
        create_subscriber create_audience delete_audience add_subscriber unsubscribe_subscriber queue_broadcast
        approve_broadcast reject_broadcast
      ),
      :view => ~w(
        search_audiences search_subscribers search_members add-audience-member-modal-open-changed add_filter
        update_filter validate_subscriber validate_audience validate_broadcast close-modal
        close-new-email-subscriber-modal close-add-audience-member-modal close-new-email-audience-modal
        close-new-email-broadcast-modal
      )
    },
    AtlasWeb.GTMLive => %{
      "gtm:write" => ~w(
        create_idea save_idea add_idea_comment create_social_idea save_social_idea create_social_post_revision
        approve_social_post_revision delete_social_post_revision delete_social_idea
      ),
      :view => ~w(
        validate_new_idea close-new-idea-modal validate_idea validate_new_social_idea close-new-social-idea-modal
        close-social-idea-modal validate_social_idea validate_social_post_revision
      )
    },
    AtlasWeb.HardwareLive => %{
      "assets:write" => ~w(create_asset),
      :view => ~w(
        search add_filter update_filter validate_new_asset close_new_asset_modal new_asset_modal_open_changed
      )
    },
    AtlasWeb.HardwareShowLive => %{
      "assets:write" => ~w(save_edit_asset),
      :view => ~w(validate_edit_asset close_edit_asset_modal edit_asset_modal_open_changed)
    },
    AtlasWeb.InsuranceLive => %{
      "insurance:write" => ~w(create_policy),
      :view => ~w(validate_new_policy close_new_policy_modal new_policy_modal_open_changed)
    },
    AtlasWeb.LabelsLive => %{"assets:write" => ~w(approve relay_token)},
    AtlasWeb.LicensesLive => %{
      # Members hold licenses:write. Issuing is for executives, as in MCP and workflows.
      ["admin:read", "licenses:write"] => ~w(create_license extend_license),
      :view => ~w(
        search add_filter update_filter validate_license filter_license_customers select_license_customer
        close_new_license_modal new_license_modal_open_changed open_extend_license validate_extension
        close_extend_license_modal
      )
    },
    AtlasWeb.LLMProviderSettingsLive => %{
      :signed_in => ~w(start_chatgpt cancel_chatgpt disconnect),
      :view => ~w(
        open_provider_modal configure_provider select_provider provider_modal_changed close_provider_modal
        request_disconnect cancel_disconnect
      )
    },
    AtlasWeb.MCPLive => %{
      "admin:write" => ~w(create_server update_server delete_server),
      :view => ~w(
        open_server_modal open_edit_server_modal close_server_modal close_edit_server_modal validate_server
        open_delete_server_modal close_delete_server_modal
      )
    },
    AtlasWeb.MoodboardLive => %{
      :signed_in => ~w(save delete),
      :view => ~w(search clear_tag clear_search new edit resource_modal_changed close_resource_modal)
    },
    AtlasWeb.MoodboardShowLive => %{
      :signed_in => ~w(comment delete_comment save delete refresh_preview),
      :view => ~w(edit_resource close_resource_modal resource_modal_changed)
    },
    AtlasWeb.NotesLive => %{
      "notes:write" => ~w(save),
      :view => ~w(preview search add_filter update_filter)
    },
    AtlasWeb.OrbitLive => %{
      :signed_in => ~w(new send select-project select-repository stop-run stop-job),
      :view => ~w(draft refresh-repositories refresh-environments thread-page history-page filter)
    },
    AtlasWeb.OutreachContactsLive => %{
      "gtm:write" => ~w(
        enroll_candidate reject_candidate record_quick_event record_event complete_recommendation
        dismiss_recommendation refresh_recommendation screenshot_pasted screenshots_pasted draft_from_screenshots
      ),
      :view => ~w(
        filter_contacts add_filter update_filter remove_staged_screenshot clear_staged_screenshots
      )
    },
    AtlasWeb.OverviewLive => %{:view => ~w(range_changed select_widget)},
    Form => %{"accounts:write" => ~w(save), :view => ~w(validate)},
    AtlasWeb.POCLive.Show => %{
      "accounts:write" => ~w(
        save_context add_timeline_entry delete_timeline_entry publish unpublish rotate_token add_scope_feature
        remove_scope_feature approve_access_request deny_access_request revoke_access_request
      )
    },
    AtlasWeb.PostalLive => %{
      "letters:write" => ~w(confirm_letter_delivery check_letter_delivery),
      :view => ~w(
        search add_filter update_filter open_letter_action close_letter_action_modal validate_postal_letter_upload
        open_letter_document
      )
    },
    AtlasWeb.PostmortemLive.Form => %{"engineering:write" => ~w(save), :view => ~w(validate toggle_domain)},
    AtlasWeb.PostmortemLive.Index => %{:view => ~w(search add_filter update_filter)},
    AtlasWeb.PostmortemLive.Show => %{
      "engineering:write" => ~w(create_action_item toggle_action_item update_action_item delete_action_item),
      :view => ~w(toggle-expand close_new_action_item close_action_item_modal)
    },
    AtlasWeb.ProjectLive.Index => %{"engineering:write" => ~w(create), :view => ~w(validate cancel_new_project)},
    AtlasWeb.ProjectLive.Show => %{
      "engineering:write" => ~w(
        save link_repository link_domain create_webhook delete_webhook delete_project remove_repository
        remove_domain rotate_error_key save_rule toggle_rule
      ),
      :view => ~w(
        validate close_link_repository close_link_domain close_delete_project select_webhook_source
        close_new_webhook new_webhook_modal_open_change dismiss_created_webhook new_rule validate_rule edit_rule
        cancel_rule rule_modal_open_change
      )
    },
    AtlasWeb.SocialPerformanceLive => %{"gtm:write" => ~w(disconnect)},
    AtlasWeb.SocialPublishingLive => %{
      "gtm:write" => ~w(save approve cancel),
      :view => ~w(change add_item remove_item remove_media)
    },
    AtlasWeb.SpecLive.Form => %{"engineering:write" => ~w(save), :view => ~w(validate toggle_domain)},
    AtlasWeb.SpecLive.Index => %{:view => ~w(add_filter update_filter)},
    AtlasWeb.SpecLive.Show => %{
      "engineering:write" => ~w(add_comment delete_comment change_status delete_spec)
    },
    AtlasWeb.SupportLive => %{
      "support:write" => ~w(set_status assign_to_self assign submit_composer),
      :view => ~w(search add_filter update_filter set_composer_mode validate_composer cancel_reply_attachment)
    },
    AtlasWeb.TasksLive => %{
      :signed_in => ~w(save complete),
      :view => ~w(search add_filter update_filter new edit close_task_modal)
    },
    AtlasWeb.TimeOffLive => %{
      "time_off_approvals:write" => ~w(review),
      "admin:write" => ~w(add_holiday remove_holiday import_holidays),
      :signed_in => ~w(report cancel),
      :view => ~w(filter new_request edit_request close_request_modal holiday_dates_changed)
    },
    AtlasWeb.UnverifiedInboxMailLive => %{"accounts:write" => ~w(accept)}
  }

  @requirements Map.new(@events, fn {view, groups} ->
                  {view, for({requirement, names} <- groups, name <- names, do: {name, requirement})}
                end)

  @doc "Refuses every event the current user may not send, before the page handles it."
  def attach(socket), do: attach_hook(socket, :event_scopes, :handle_event, &authorize/3)

  @doc """
  Continues when the current user may send `event` to this page, and otherwise halts
  with a `:refused` flash, which the layouts show. Upload callbacks run without an event, so a page that stores a
  file in one calls this first.
  """
  def authorize(event, _params, socket) do
    requirement = requirement(socket.view, event)

    if permitted?(requirement, socket.assigns.current_user) do
      {:cont, clear_flash(socket, :refused)}
    else
      {:halt, put_flash(socket, :refused, refusal(requirement))}
    end
  end

  @doc "A write scope or list of scopes, `:signed_in`, `:view`, or `nil` for an event nobody classified."
  def requirement(view, event) do
    Enum.find_value(Map.get(@requirements, view, []), fn {name, requirement} ->
      if matches?(name, event), do: requirement
    end)
  end

  @doc "Whether the current user may send `event`, for pages that hide controls they would refuse."
  def allowed?(socket, event), do: socket.view |> requirement(event) |> permitted?(socket.assigns.current_user)

  @doc "Every classified event, as `{view, name, requirement}`."
  def all, do: for({view, events} <- @requirements, {name, requirement} <- events, do: {view, name, requirement})

  defp permitted?(nil, _user), do: false
  defp permitted?(requirement, _user) when requirement in [:view, :signed_in], do: true
  defp permitted?(scopes, user), do: scopes |> List.wrap() |> Enum.all?(&Users.has_scope?(user, &1))

  defp matches?(name, event) do
    case String.split_at(name, -1) do
      {prefix, "*"} -> String.starts_with?(event, prefix)
      _ -> name == event
    end
  end

  defp refusal(nil), do: gettext("This action is not available.")

  defp refusal(scopes) do
    gettext("Your role does not allow this. Ask an Atlas administrator for %{scope}.",
      scope: scopes |> List.wrap() |> Enum.join(", ")
    )
  end
end
