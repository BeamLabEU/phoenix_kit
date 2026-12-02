defmodule PhoenixKitWeb.Hooks.InvitationHookMessagesTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.Hooks.InvitationHook

  @retry "Failed to accept invitation. Please try again."
  @over "This invitation is no longer valid."

  describe "accept_error_message/1" do
    test "a refusal no second click can change says the invitation is over" do
      for reason <- [
            :not_pending,
            :invitation_not_authorized,
            :organization_not_found,
            :organization_not_active,
            :organization_managed,
            :organization_not_active_managed,
            :relationship_type_archived
          ] do
        assert InvitationHook.accept_error_message(reason) == @over, inspect(reason)
      end
    end

    test "expiry and an unproven address keep their own wording" do
      assert InvitationHook.accept_error_message(:expired) == "This invitation has expired."

      assert InvitationHook.accept_error_message(:unconfirmed) ==
               "Confirm your email address before accepting this invitation."
    end

    test "anything else, a forged uuid included, stays generic" do
      for reason <- [:not_found, :not_invitee, :forbidden, {:could_not_record_admission, :x}] do
        assert InvitationHook.accept_error_message(reason) == @retry, inspect(reason)
      end
    end
  end
end
