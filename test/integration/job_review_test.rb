require "test_helper"

class JobReviewTest < ActionDispatch::IntegrationTest
  setup do
    @password = SecureRandom.hex(24)
    organization = Organization.create!(name: "Sunrise Solar")
    foreign_organization = Organization.create!(name: "Hill Solar")
    @technician = create_staff(organization, "technician", :technician)
    @coordinator = create_staff(organization, "coordinator", :coordinator)
    @job = organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane", technician: @technician)
    @foreign_coordinator = create_staff(foreign_organization, "foreign", :coordinator)
  end

  test "a technician submits and resubmits, and a coordinator sends back and approves" do
    item = @job.checklist_items.create!(title: "Survey roof", completed_at: Time.current)
    assert @job.in_progress?
    sign_in(@technician)
    get job_path(@job)
    assert_select "dd", "In progress"
    assert_select "button", "Submit for review"

    patch submit_for_review_job_path(@job)
    assert_response :see_other
    assert_redirected_to job_path(@job)
    assert @job.reload.awaiting_review?
    follow_redirect!
    assert_select "dd", "Awaiting review"
    assert_select "button", text: "Approve", count: 0

    sign_in(@coordinator)
    get job_path(@job)
    assert_select "button", "Approve"
    assert_select "label", "Reason for sending back"
    patch send_back_job_path(@job), params: { review_note: "  Confirm the roof measurements.  " }
    assert_response :see_other
    assert @job.reload.in_progress?
    assert_equal "Confirm the roof measurements.", @job.review_note

    sign_in(@technician)
    get job_path(@job)
    assert_select "p", "Confirm the roof measurements."
    patch job_checklist_item_path(@job, item), params: { state: "pending" }
    assert_response :see_other
    patch job_checklist_item_path(@job, item), params: { state: "complete" }
    assert_response :see_other
    patch submit_for_review_job_path(@job)
    assert_response :see_other
    assert @job.reload.awaiting_review?

    sign_in(@coordinator)
    patch approve_job_path(@job)
    assert_response :see_other
    assert @job.reload.approved?
    assert_equal "Confirm the roof measurements.", @job.review_note
    get jobs_path
    assert_select ".job-list li", text: /Approved/
  end

  test "empty and incomplete checklists explain why submission is blocked" do
    sign_in(@technician)
    get job_path(@job)
    assert_select "p", /at least one checklist item/
    assert_select "button", text: "Submit for review", count: 0
    assert_no_changes -> { @job.reload.attributes } do
      patch submit_for_review_job_path(@job)
      assert_response :unprocessable_content
      assert_select '[role="alert"] li', /at least one checklist item/
    end

    @job.checklist_items.create!(title: "Survey roof")
    get job_path(@job)
    assert_select "p", /Complete all checklist items/
    assert_select "button", text: "Submit for review", count: 0
    assert_no_changes -> { @job.reload.attributes } do
      patch submit_for_review_job_path(@job)
      assert_response :unprocessable_content
      assert_select '[role="alert"] li', /Complete all checklist items/
    end
  end

  test "a send-back requires a note and approval requires an awaiting-review job" do
    sign_in(@coordinator)
    assert_no_changes -> { @job.reload.attributes } do
      patch approve_job_path(@job)
      assert_response :unprocessable_content
      assert_select '[role="alert"] li', "Only jobs awaiting review can be approved."
    end

    @job.update!(status: :awaiting_review, review_note: "Previous reason")
    [{}, { review_note: "  " }].each do |parameters|
      assert_no_changes -> { @job.reload.attributes } do
        patch send_back_job_path(@job), params: parameters
        assert_response :unprocessable_content
        assert_select '[role="alert"] li', "Enter a reason for sending this job back."
      end
    end
  end

  test "a repeated submission is rejected without changing the job" do
    @job.checklist_items.create!(title: "Survey roof", completed_at: Time.current)
    sign_in(@technician)
    patch submit_for_review_job_path(@job)
    assert_response :see_other

    assert_no_changes -> { @job.reload.attributes } do
      patch submit_for_review_job_path(@job)
      assert_response :unprocessable_content
      assert_select '[role="alert"] li', "Only jobs in progress can be submitted for review."
    end
  end

  test "checklist writes are locked while awaiting review or approved" do
    complete_item = @job.checklist_items.create!(title: "Survey roof", completed_at: Time.current)
    pending_item = @job.checklist_items.create!(title: "Confirm access")
    sign_in(@coordinator)

    %i[awaiting_review approved].each do |status|
      @job.update!(status: status)

      assert_no_difference("ChecklistItem.count") do
        post job_checklist_items_path(@job), params: { checklist_item: { title: "New task" } }
        assert_response :unprocessable_content
        assert_select "p[role='alert']", /only be changed while the job is in progress/
      end

      assert_no_changes -> { complete_item.reload.attributes } do
        patch job_checklist_item_path(@job, complete_item), params: { state: "pending" }
        assert_response :unprocessable_content
        assert_select "button", text: "Reopen", count: 0
      end

      assert_no_changes -> { pending_item.reload.attributes } do
        patch job_checklist_item_path(@job, pending_item), params: { state: "complete" }
        assert_response :unprocessable_content
        assert_select "button", text: "Mark complete", count: 0
      end
    end
  end

  test "only the assigned technician submits and only an in-organization coordinator reviews" do
    @job.checklist_items.create!(title: "Survey roof", completed_at: Time.current)
    assert_no_changes -> { @job.reload.attributes } do
      sign_in(@coordinator)
      patch submit_for_review_job_path(@job)
      assert_response :forbidden

      sign_in(create_staff(@job.organization, "other-technician", :technician))
      patch submit_for_review_job_path(@job)
      assert_response :not_found
    end

    @job.update!(status: :awaiting_review)
    assert_no_changes -> { @job.reload.attributes } do
      sign_in(@technician)
      patch approve_job_path(@job)
      assert_response :forbidden
      patch send_back_job_path(@job), params: { review_note: "Fix this" }
      assert_response :forbidden

      sign_in(@foreign_coordinator)
      patch approve_job_path(@job)
      assert_response :not_found
      patch send_back_job_path(@job), params: { review_note: "Fix this" }
      assert_response :not_found
    end
  end

  test "job creation ignores status and review note parameters" do
    sign_in(@coordinator)
    post jobs_path, params: {
      job: { customer_name: "New Customer", site_address: "New Lane", status: "approved", review_note: "Forged note" }
    }

    assert_response :see_other
    job = @job.organization.installation_jobs.find_by!(customer_name: "New Customer")
    assert job.in_progress?
    assert_nil job.review_note
  end

  private

  def create_staff(organization, name, role)
    organization.users.create!(email_address: "#{name}@example.test", password: @password, role: role)
  end

  def sign_in(user)
    post session_path, params: { email_address: user.email_address, password: @password }
    assert_response :see_other
  end
end
