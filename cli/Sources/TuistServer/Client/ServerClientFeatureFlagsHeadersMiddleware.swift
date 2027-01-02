import Foundation
import HTTPTypes
import OpenAPIRuntime

struct ServerClientFeatureFlagsHeadersMiddleware: ClientMiddleware {
    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request

        if ["getDeviceCode", "refreshToken", "authenticate", "authenticateApple"].contains(operationID),
           let name = HTTPField.Name("x-tuist-identity")
        {
            request.headerFields[name] = "user-v1"
        }

        if let headerValue = ClientFeatureFlags.headerValue(),
           let headerName = HTTPField.Name(ClientFeatureFlags.headerName)
        {
            request.headerFields[headerName] = headerValue
        }

        return try await next(request, body, baseURL)
    }
}
