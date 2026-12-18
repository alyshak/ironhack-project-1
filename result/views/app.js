var app = angular.module('catsvsdogs', []);

// Decide which namespace to use, but always use the /result/socket.io path
var namespace = '/'; // default namespace
if (window.location.pathname.indexOf('/result') === 0) {
  namespace = '/result';  // /result namespace
}

// Connect using the chosen namespace, but ALWAYS path: '/result/socket.io'
var socket = io(namespace, {
  path: '/result/socket.io',
  transports: ['websocket', 'polling']
});

app.controller('statsCtrl', function($scope) {
  $scope.aPercent = 0;
  $scope.bPercent = 0;
  $scope.aVotes = 0;
  $scope.bVotes = 0;

  var updateScores = function() {
    socket.on('scores', function (json) {
      var data = JSON.parse(json);
      var a = parseInt(data.a || 0);
      var b = parseInt(data.b || 0);

      var percentages = getPercentages(a, b);

      $scope.$apply(function () {
        $scope.aPercent = percentages.a;
        $scope.bPercent = percentages.b;
        $scope.aVotes = a;
        $scope.bVotes = b;
        $scope.total = a + b;
      });
    });
  };

  var init = function() {
    updateScores();
  };

  // "message" is just an example event to signal readiness
  socket.on('message', function(data) {
    init();
  });
});

function getPercentages(a, b) {
  if (a + b > 0) {
    var percA = Math.round(a / (a + b) * 100);
    return { a: percA, b: 100 - percA };
  }
  return { a: 0, b: 0 };
}
