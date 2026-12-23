var SpitiCaptureWebPage = function() {};

SpitiCaptureWebPage.prototype = {
    run: function(arguments) {
        var selection = "";
        try {
            selection = window.getSelection ? window.getSelection().toString() : "";
        } catch (e) {
            selection = "";
        }
        arguments.completionFunction({
            "url": document.URL || "",
            "title": document.title || "",
            "selection": selection || ""
        });
    },
    finalize: function(arguments) {}
};

var ExtensionPreprocessingJS = new SpitiCaptureWebPage();
