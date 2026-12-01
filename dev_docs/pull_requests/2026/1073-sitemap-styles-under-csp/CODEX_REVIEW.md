# Review of PR #1073

**BUG - MEDIUM.** An installation with braces in its URL prefix could render a sitemap with a broken CSS link. Inside an XSL literal result attribute, `{1+1}` evaluates to `2`, even after XML escaping. The controller now doubles braces when writing the XSL attribute. The ordinary HTML link keeps literal braces. A regression test compares both outputs for the same prefix.

The earlier prefix escaping and responsive column fixes are present. The release note about purging cached sitemap assets after a rolling deployment still applies.

The targeted ExUnit run included the sitemap controller and prefix tests. I also ran all four packaged stylesheets through libxslt and checked that a doubled brace expression produced the literal CSS path.
