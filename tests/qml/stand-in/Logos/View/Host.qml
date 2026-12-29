pragma Singleton
import QtQuick

// Stands in for what Basecamp's host gives an app's page.
QtObject {
    property bool active: true
    function sourceFor(url) { return "" }
    function release(url) {}
}
