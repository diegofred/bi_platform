require "rails_helper"

# Destructive-action confirmation (application-ui-experience): the shared
# confirm dialog must complete the action on Confirm and abort it on
# Cancel/Escape. The browser-level click path (Turbo.config.forms.confirm
# awaiting dialog.returnValue) is covered by live Playwright verification
# (qa/QA_REPORT.md); this spec pins the markup contract that makes it work:
# the dialog's buttons live inside a form[method=dialog], so native dialog
# submission sets returnValue to the activated button's value and closes the
# dialog. Regression guard for the inert-dialog defect (BUG-1).
RSpec.describe "Destructive action confirmation", type: :system do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }

  before do
    driven_by :rack_test
    create(:membership, organization:, user: owner, role: "owner")
    visit new_session_path
    fill_in "email_address", with: owner.email_address
    fill_in "password", with: owner.password
    click_on "Sign in"
  end

  it "renders the confirm buttons inside a form[method=dialog] with cancel/confirm values" do
    dataset = create(:dataset, organization:, name: "Disposable dataset")

    visit dataset_path(dataset)

    dialog = page.find("dialog#turbo-confirm", visible: :all)
    form = dialog.find("form[method=dialog]", visible: :all)
    cancel = form.find("button[value=cancel]", visible: :all)
    confirm = form.find("button[value=confirm]", visible: :all)
    expect(cancel.text).to eq("Cancel")
    expect(confirm.text).to eq("Confirm")
  end

  it "destroys the record when the destructive form is submitted" do
    dataset = create(:dataset, organization:, name: "Disposable dataset")

    visit datasets_path

    expect do
      # rack_test submits the form directly (no JS confirm step); the
      # browser-level confirm path is verified live (see spec header).
      within("tr", text: "Disposable dataset") do
        click_on "Delete"
      end
    end.to change(Dataset, :count).by(-1)

    within('#toasts[aria-live="polite"]') do
      expect(page).to have_text("deleted.")
    end
    expect(page).to have_text("No datasets yet.")
  end
end
