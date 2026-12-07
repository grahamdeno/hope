// Share > Hope from Safari: hands the extension the page he is looking at (its address, title and HTML), so
// "Add to her library" can keep the story without opening the page again. It only reads the open page; it makes
// no requests and changes nothing on it.
var StoryPage = function() {};

StoryPage.prototype = {
    run: function(parameters) {
        parameters.completionFunction({
            "url": document.URL,
            "title": document.title,
            "html": document.documentElement.outerHTML
        });
    },
    finalize: function(parameters) {}
};

var ExtensionPreprocessingJS = new StoryPage;
