// runs on the phone, while the app is open on the watch: fetches the rows (see ../../../default.nix) when it starts,
// and whenever the watch asks for them, and passes them on as they are
var URL = 'http://anuramat-root:7471/';

function refresh() {
  var request = new XMLHttpRequest();
  request.onload = function () {
    Pebble.sendAppMessage(
      request.status === 200 ? { ROWS: request.responseText } : { ERROR: 'http ' + request.status }
    );
  };
  request.onerror = function () {
    Pebble.sendAppMessage({ ERROR: 'no connection, tailscale?' });
  };
  request.open('GET', URL);
  request.send();
}

Pebble.addEventListener('ready', refresh);
Pebble.addEventListener('appmessage', refresh);
