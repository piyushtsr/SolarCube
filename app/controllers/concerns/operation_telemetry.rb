module OperationTelemetry
  private

  def log_operation(operation)
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
  rescue StandardError => error
    exception = error
    raise
  ensure
    duration_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000
    status = exception ? ActionDispatch::ExceptionWrapper.status_code_for_exception(exception.class.name) : response.status
    event = {
      event: "solarcube.operation",
      operation: operation,
      request_id: request.request_id,
      duration_ms: duration_ms.round(1),
      status: status,
      outcome: operation_outcome(status)
    }
    failure = exception || @operation_failure
    event[:error_class] = failure.class.name if failure && status >= 500
    if @operation_photo_errors.present?
      event[:skipped_photos] = @operation_photo_errors.size
      event[:photo_error_classes] = @operation_photo_errors.uniq
    end
    digest = ENV["SOLARCUBE_RELEASE_IMAGE"].to_s[/@(sha256:[a-f0-9]{64})\z/, 1]
    event[:release_digest] = digest if digest

    level = status >= 500 || event[:outcome] == "partial_success" ? :warn : :info
    Rails.logger.public_send(level, event.to_json)
  end

  def operation_outcome(status)
    return "failure" if status >= 500
    return "partial_success" if @operation_photo_errors.present?
    return "success" if status.in?(200..299) || @operation_succeeded

    "rejected"
  end
end
