/**
 * ============================================================================
 * PhoneAtlas Remote Validation Configuration API - Google Apps Script
 * ============================================================================
 * 
 * Objective:
 * Provides a read-only public GET API for multiple mobile applications using
 * PhoneAtlas, allowing each application to independently enable or disable
 * international phone number validation.
 * 
 * Google Spreadsheet Structure:
 * -------------------------------------------------------------
 * | appId                     | isValidateNumber |
 * |---------------------------|------------------|
 * | com.company.app1          | TRUE             |
 * | com.company.app2          | FALSE            |
 * -------------------------------------------------------------
 * 
 * API Endpoint Usage:
 *   GET https://script.google.com/macros/s/<DEPLOYMENT_ID>/exec?appId=com.company.app1
 * 
 * Expected Success JSON Response:
 *   {
 *     "appId": "com.company.app1",
 *     "isValidateNumber": true
 *   }
 * 
 * Error JSON Response:
 *   {
 *     "status": "error",
 *     "message": "Configuration not found for appId",
 *     "appId": "com.company.unknown"
 *   }
 */

/**
 * Handles incoming HTTP GET requests.
 * 
 * @param {Object} e - Event parameter containing HTTP query parameters.
 * @return {GoogleAppsScript.Content.TextOutput} JSON response.
 */
function doGet(e) {
  try {
    // 1. Validate that the 'appId' query parameter is present and non-empty
    if (!e || !e.parameter || !e.parameter.appId || e.parameter.appId.toString().trim() === '') {
      return createJsonResponse({
        status: 'error',
        message: 'Missing required query parameter: appId',
        appId: null
      });
    }

    var targetAppId = e.parameter.appId.toString().trim();

    // 2. Open spreadsheet
    // If the script is container-bound to your Google Sheet:
    var ss = SpreadsheetApp.getActiveSpreadsheet();

    // If your script is standalone and was previously using openById, uncomment and preserve your ID:
    // var ss = SpreadsheetApp.openById('YOUR_SPREADSHEET_ID_HERE');

    if (!ss) {
      return createJsonResponse({
        status: 'error',
        message: 'Spreadsheet access error: Unable to open configuration spreadsheet'
      });
    }

    var sheet = ss.getActiveSheet();
    var data = sheet.getDataRange().getValues();

    if (!data || data.length < 2) {
      return createJsonResponse({
        status: 'error',
        message: 'Spreadsheet contains no configuration rows',
        appId: targetAppId
      });
    }

    // 3. Dynamically find the column indices for 'appId' and 'isValidateNumber'
    var headerRow = data[0];
    var appIdColIndex = -1;
    var validateColIndex = -1;

    for (var c = 0; c < headerRow.length; c++) {
      var header = headerRow[c] != null ? headerRow[c].toString().trim().toLowerCase() : '';
      if (header === 'appid') {
        appIdColIndex = c;
      } else if (header === 'isvalidatenumber') {
        validateColIndex = c;
      }
    }

    // Default to Column A (0) and Column B (1) if standard columns are used
    if (appIdColIndex === -1) appIdColIndex = 0;
    if (validateColIndex === -1) validateColIndex = 1;

    // 4. Scan spreadsheet rows for exact App ID match and detect duplicates
    var matchCount = 0;
    var rawValidationValue = null;

    for (var r = 1; r < data.length; r++) {
      var row = data[r];
      var rowAppId = row[appIdColIndex] != null ? row[appIdColIndex].toString().trim() : '';

      // Ignore empty rows
      if (rowAppId === '') continue;

      if (rowAppId === targetAppId) {
        matchCount++;
        rawValidationValue = row[validateColIndex];
      }
    }

    // Handle duplicate App IDs
    if (matchCount > 1) {
      return createJsonResponse({
        status: 'error',
        message: 'Duplicate configuration entries found for appId in spreadsheet',
        appId: targetAppId
      });
    }

    // Handle unknown App ID (do not silently apply another application's configuration)
    if (matchCount === 0) {
      return createJsonResponse({
        status: 'error',
        message: 'Configuration not found for appId',
        appId: targetAppId
      });
    }

    // 5. Parse and validate boolean isValidateNumber value
    var isValidateNumber;
    if (typeof rawValidationValue === 'boolean') {
      isValidateNumber = rawValidationValue;
    } else if (typeof rawValidationValue === 'string') {
      var normalized = rawValidationValue.trim().toLowerCase();
      if (normalized === 'true') {
        isValidateNumber = true;
      } else if (normalized === 'false') {
        isValidateNumber = false;
      } else {
        return createJsonResponse({
          status: 'error',
          message: 'Invalid configuration value for isValidateNumber: must be boolean TRUE or FALSE',
          appId: targetAppId
        });
      }
    } else if (typeof rawValidationValue === 'number') {
      if (rawValidationValue === 1) {
        isValidateNumber = true;
      } else if (rawValidationValue === 0) {
        isValidateNumber = false;
      } else {
        return createJsonResponse({
          status: 'error',
          message: 'Invalid configuration value for isValidateNumber: must be boolean TRUE or FALSE',
          appId: targetAppId
        });
      }
    } else {
      return createJsonResponse({
        status: 'error',
        message: 'Invalid configuration value for isValidateNumber: must be boolean TRUE or FALSE',
        appId: targetAppId
      });
    }

    // 6. Return successful configuration JSON
    return createJsonResponse({
      appId: targetAppId,
      isValidateNumber: isValidateNumber
    });

  } catch (err) {
    return createJsonResponse({
      status: 'error',
      message: 'Spreadsheet access error: ' + (err.message || err.toString())
    });
  }
}

/**
 * Serializes an object as a JSON response with the application/json MIME type.
 * 
 * @param {Object} payload - Object to serialize.
 * @return {GoogleAppsScript.Content.TextOutput}
 */
function createJsonResponse(payload) {
  return ContentService.createTextOutput(JSON.stringify(payload))
    .setMimeType(ContentService.MimeType.JSON);
}

/**
 * Local test helper to verify script logic in the Apps Script editor without HTTP requests.
 */
function testConfiguration() {
  var test1 = doGet({ parameter: { appId: 'com.company.app1' } });
  Logger.log('Test 1 (com.company.app1): ' + test1.getContent());

  var testUnknown = doGet({ parameter: { appId: 'com.unknown.app' } });
  Logger.log('Test Unknown: ' + testUnknown.getContent());

  var testMissing = doGet({ parameter: {} });
  Logger.log('Test Missing: ' + testMissing.getContent());
}
