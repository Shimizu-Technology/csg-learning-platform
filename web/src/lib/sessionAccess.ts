import type { ApiResponse } from './api'

const ACCESS_DENIED_CODES = new Set([
  'account_not_authorized',
  'account_archived',
  'course_signup_closed',
  'identity_unverified',
  'identity_conflict',
])

export function isAccessDeniedResponse(response: Pick<ApiResponse<unknown>, 'status' | 'errorCode'>) {
  return response.status === 403 && Boolean(response.errorCode && ACCESS_DENIED_CODES.has(response.errorCode))
}
