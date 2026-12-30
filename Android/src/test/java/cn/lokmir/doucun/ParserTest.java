package cn.lokmir.doucun;
import org.junit.Test;
import org.json.*;
import static org.junit.Assert.*;

public class ParserTest {
    @Test public void originalLiveCovers(){
        String key="https://sns-img-qc.xhscdn.com/notes/0123456789abcdef";
        assertTrue(Parser.originalPhoto(key));
        assertTrue(Parser.originalPhoto(key.replace("-qc","-qn")));
        assertFalse(Parser.originalPhoto(key+"!h5_1080jpg"));
        assertFalse(Parser.originalPhoto(key.replace("-qc","-webpic-qc")));
        assertTrue(Parser.refreshPoster(true,true,"original"));
        assertTrue(Parser.refreshPoster(true,false,"original"));
        assertFalse(Parser.refreshPoster(true,false,"live-original"));
        assertFalse(Parser.refreshPoster(false,true,""));
    }
    @Test public void compilationFollowsPairedSlotsOnly()throws Exception{
        JSONArray list=new JSONArray();
        for(String id:new String[]{"1p","1m","2p","3p","3m","4v"})list.put(new JSONObject().put("id",id));
        assertNull(Tasks.compilation(list,"1234567890"));
        assertNull(Tasks.compilation(new JSONArray().put(list.get(0)).put(list.get(1)),"xhs-note"));
        JSONObject movie=Tasks.compilation(list,"xhs-note");
        assertEquals("[\"1m\",\"3m\"]",movie.getJSONArray("slots").toString());
        assertEquals("silent:"+movie.getJSONArray("slots"),movie.getString("edition"));
    }
    @Test public void publicNoteIdentityAndDomains(){
        String id="abcdef0123456789abcdef01",page="https://www.xiaohongshu.com/discovery/item/"+id+"?xsec_token=sample";
        assertEquals("https://xhslink.com/o/Example",Parser.link("分享 https://xhslink.com/o/Example 复制"));
        assertEquals("xhs-"+id,Parser.work(page));
        assertEquals("",Parser.logLink(page));
        assertTrue(Parser.allowed("https://sns-video-v6.xhscdn.com/test",true));
        assertFalse(Parser.allowed("https://sns.xhscdn.com.example.org/test",true));
        assertNull(Parser.link("https://xhslink.com.example.org/o/Example"));
        assertNull(Parser.link("https://www.xiaohongshu.com/login"));
    }
    @Test public void sixAttemptsIncludeOriginalAndRefresh()throws Exception{
        JSONArray urls=new JSONArray().put("a").put("b").put("c").put("d");
        assertEquals("[\"a\",\"b\",\"c\",\"d\",\"a\",\"b\"]",Parser.attempts(urls,0).toString());
        assertEquals("[\"a\"]",Parser.attempts(urls,5).toString());
        assertEquals(0,Parser.attempts(urls,6).length());
        assertEquals(6,Parser.attempts(new JSONArray().put("a"),0).length());
    }
    @Test public void tryIndependentMirrorBeforeRepeatingPlaybackHost()throws Exception{
        String base="https://aweme.snssdk.com/aweme/v1/play/?video_id=abc_1&line=0";
        String mirror="https://v3.douyinvod.com/a.mp4?signature=abc%2F1";
        JSONArray plan=Parser.routes(new JSONArray().put(base).put(mirror),0);
        assertEquals(base,plan.getString(0));assertEquals(mirror,plan.getString(1));
        assertEquals(base.replace("line=0","line=1"),plan.getString(2));
        assertEquals(6,plan.length());
    }
    @Test public void recoverOnlyMatchingMotionFromStaticPage()throws Exception{
        String page="https://www.douyin.com/note/1234567890123";
        String photo="https://p3.douyinpic.com/photokey123456~preview.jpg";
        String clip="https://v3.douyinvod.com/motion.mp4";
        JSONObject item=new JSONObject().put("kind","image").put("imageIndex",1).put("url",photo);
        JSONObject current=new JSONObject().put("page",page).put("hasStructuredImages",true)
            .put("candidates",new JSONArray().put(item));
        JSONObject original=new JSONObject(current.toString());
        JSONObject prior=original.getJSONArray("candidates").getJSONObject(0);
        prior.put("pairedVideoURLs",new JSONArray().put(clip));
        original.put("page",page+"1");
        Parser.supplementMotion(current,original);assertFalse(item.has("pairedVideoURLs"));
        original.put("page",page);prior.put("imageIndex",2);
        Parser.supplementMotion(current,original);assertFalse(item.has("pairedVideoURLs"));
        prior.put("imageIndex",1).put("url",photo.replace("preview","original"));
        Parser.supplementMotion(current,original);
        assertEquals(clip,item.getJSONArray("pairedVideoURLs").getString(0));
    }
    @Test public void switchOnlyPlainPlaybackLines()throws Exception{
        String base="https://aweme.snssdk.com/aweme/v1/play/?video_id=abc_1&line=0&ratio=720p&logo_name=abc";
        JSONArray plan=Parser.routes(new JSONArray().put(base),0);
        assertEquals(6,plan.length());
        for(int n=0;n<3;n++)assertEquals(base.replace("line=0","line="+n),plan.getString(n));
        for(String raw:new String[]{base+"&token=x",base+"&line=0",base+"&video_id=b",base+"#fragment",
            base.replace("play/","other/"),base.replace("aweme.","other."),base.replace("https:","http:")})
            assertNull(Parser.alternateLine(raw,1));
        assertNull(Parser.alternateLine(base,3));
        assertEquals(1,Parser.routes(new JSONArray().put(base),5).length());
    }
    @Test public void exhaustedRefreshKeepsOnlySafeOriginalSources()throws Exception{
        String original="https://v3.douyinvod.com/file.mp4";
        JSONObject old=Parser.item("1v",true,new JSONArray().put(original))
            .put("attempted",new JSONArray().put(original));
        assertEquals(original,Parser.remainingRoutes(old).getString(0));
        old.put("urls",new JSONArray().put(original+"?expires=1700000000").put("https://unknown.invalid/x"));
        assertEquals(0,Parser.remainingRoutes(old).length());
    }
    @Test public void inspectionStaysOnSameWork(){
        String note="https://www.douyin.com/note/1234567890123";
        String mobile="https://m.douyin.com/share/note/1234567890123/";
        assertEquals(mobile,Parser.inspectionPage(note));
        assertEquals(note,Parser.inspectionPage(mobile));
        String slides=note.replace("note","slides");
        assertEquals(slides,Parser.inspectionPage(slides));
        assertNull(Parser.inspectionPage("https://unknown.invalid/"));
    }
    @Test public void errorLinksArePublicAndClean(){
        String id="1234567890123456789",shortURL="https://v.douyin.com/Mock-X_3/";
        String page="https://www.iesdouyin.com/share/video/"+id+"/?mid=23&signature=secret#text";
        assertEquals("https://www.douyin.com/video/"+id,Parser.logLink(page));
        assertEquals("https://www.douyin.com/note/"+id,Parser.logLink(page.replace("video","note")));
        assertEquals("https://www.douyin.com/slides/"+id,Parser.logLink(page.replace("video","slides")));
        assertEquals(shortURL,Parser.logLink(shortURL+"?trace=hidden"));
        assertEquals("https://www.douyin.com/video/"+id,Parser.logLink("https://www.douyin.com/?modal_id="+id));
        for(String bad:new String[]{null,"","https://user@v.douyin.com/key/","https://a.douyinvod.com/file.mp4",
                "https://www.douyin.com/user/"+id,"https://douyin.com.evil.org/video/"+id,
                "https://www.douyin.com/?modal_id="+id+"&modal_id="+id+"1",
                "https://www.douyin.com/?next=/video/"+id,"https://v.douyin.com/a/b","https://v.douyin.com/%0a"})
            assertEquals("",Parser.logLink(bad));
    }
    @Test public void samePublicPlayEntryMayIssueFreshRouteOnlyOnce()throws Exception{
        String id="1234567890123456789",page="https://www.douyin.com/video/"+id;
        String play=WM.replace("playwm","play")+QUERY;
        JSONArray old=new JSONArray().put(Parser.item("1v",true,new JSONArray().put(play)).put("standalone",true));
        JSONArray retry=Parser.renewedVideo(id,page,old,old);
        assertEquals(1,retry.length());
        assertEquals(play,retry.getJSONObject(0).getJSONArray("urls").getString(0));
        assertEquals(0,Parser.renewedVideo(id,page,retry,old).length());
        assertEquals(0,Parser.renewedVideo(id,page+"8",old,old).length());
        for(String invalid:new String[]{play.replace("snssdk.com","douyin.com"),play+"&video_id=x",play.replace("/play/","/other/")}){
            JSONArray task=new JSONArray().put(Parser.item("1v",true,new JSONArray().put(invalid)).put("standalone",true));
            assertEquals(0,Parser.renewedVideo(id,page,task,task).length());
        }
    }
    @Test public void observedDeliveryOnlyFromVideoCDN(){
        String start="https://v5-jx-daily-cold.douyinvod.com/clip";
        String dest="https://down-updatekh18.hbtl.cn/path?sig=test%2F1";
        assertEquals(dest,Parser.redirect(start,dest,true,false));
        assertEquals(start,Parser.redirect(dest,start,true,false));
        assertFalse(Parser.allowed(dest,true));
        assertNull(Parser.redirect(start,dest,false,false));
        assertNull(Parser.redirect("https://www.douyin.com/video/12345678901",dest,true,false));
        for(String unsafe:new String[]{"hbtl.cn","other.hbtl.cn","user@down-updatekh18.hbtl.cn",
                "down-updatekh18.hbtl.cn.evil.example","down-updatekh18.hbtl.cn:8443"})
            assertNull(Parser.redirect(start,"https://"+unsafe+"/clip",true,false));
        assertNull(Parser.redirect(start,dest.replace("https:","http:"),true,false));
    }
    @Test public void pages(){
        assertEquals("https://v.douyin.com/abc/",Parser.link("作品 https://v.douyin.com/abc/ 复制"));
        assertNull(Parser.link("https://douyin.com.evil.com/"));
        assertNull(Parser.link("https://douyin.com@evil.com/"));
        assertNull(Parser.link("https://v.douyin.com/a https://v.douyin.com/b"));
        assertFalse(Parser.allowed("http://v.douyin.com/a",true));
        assertFalse(Parser.allowed("https://127.0.0.1/a",true));
    }
    @Test public void labelIsNeverSavedInsteadOfStandaloneVideo()throws Exception{
        String icon="https://p3-sign.douyinpic.com/obj/aweme-client-static-resource/selected_dark_icon.png";
        JSONArray entries=new JSONArray().put(new JSONObject().put("kind","video").put("url","https://a.douyinvod.com/v"))
            .put(new JSONObject().put("kind","image").put("imageIndex",1).put("url",icon));
        JSONArray result=Parser.plan(new JSONObject().put("hasStructuredAlbum",true).put("candidates",entries),true);
        assertEquals(1,result.length());
        assertTrue(result.getJSONObject(0).getBoolean("standalone"));
        assertTrue(result.getJSONObject(0).getBoolean("video"));
    }
    @Test public void mixed() throws Exception {
        JSONObject p=new JSONObject("{candidates:[{kind:'video',url:'https://a.douyinvod.com/wrong'},{imageIndex:1,kind:'image',url:'https://a.byteimg.com/i',pairedVideoURLs:['https://a.douyinvod.com/clip']},{albumIndex:2,kind:'video',url:'https://a.douyinvod.com/v'}]}");
        assertEquals(3,Parser.plan(p,true).length());
        assertEquals(2,Parser.plan(p,false).length());
        assertEquals("1m",Parser.plan(p,true).getJSONObject(1).getString("id"));
        assertEquals(1,Parser.plan(new JSONObject("{candidates:[{kind:'video',url:'https://a.douyinvod.com/v'},{kind:'video',url:'https://a.douyinvod.com/x'}]}"),true).length());
    }
    private static final String WM="https://aweme.snssdk.com/aweme/v1/playwm/";
    private static final String QUERY="?video_id=clip_1-A&ratio=720p&signature=a%2Fb+%3D";
    @Test public void playbackOrder() throws Exception {
        String direct="https://v3.douyinvod.com/video/a";
        JSONObject clip=new JSONObject().put("kind","video").put("url",WM+QUERY)
            .put("alternativeURLs",new JSONArray().put(direct).put(direct));
        JSONObject page=new JSONObject().put("candidates",new JSONArray().put(clip));
        JSONArray urls=Parser.plan(page,true).getJSONObject(0).getJSONArray("urls");
        assertEquals(2,urls.length());
        assertEquals(direct,urls.getString(0));
        assertEquals(WM.replace("playwm","play")+QUERY,urls.getString(1));
        assertEquals(urls.toString(),Parser.videoURLs(urls).toString());
    }
    @Test public void noMarkedFallback() throws Exception {
        JSONArray raw=new JSONArray().put(WM).put(WM+QUERY+"&video%5Fid=other")
            .put(WM+"?video_id=a%2Fb").put(WM.replace("aweme.snssdk.com","a.douyinvod.com")+QUERY)
            .put(WM.replace("https:", "http:")+QUERY);
        assertEquals(0,Parser.videoURLs(raw).length());
        assertTrue(Parser.watermarked(java.net.URI.create(WM+QUERY)));
    }
    @Test public void onlyMarkedEndpoint() throws Exception {
        String input=WM.substring(0,WM.length()-1)+QUERY;
        assertEquals(input.replace("playwm","play"),Parser.videoURLs(new JSONArray().put(input)).getString(0));
    }
    @Test public void secureRedirect(){
        String start="https://v1.douyinvod.com/video/a";
        String target="http://v2.douyinvod.com:80/movie?sig=x%2Fy+z&ratio=1";
        assertEquals("https://v2.douyinvod.com/movie?sig=x%2Fy+z&ratio=1",Parser.redirect(start,target,true,false));
        assertNull(Parser.redirect(start,target,true,true));
        assertNull(Parser.redirect(start,target,false,false));
        for(String bad:new String[]{WM+QUERY,"http://127.0.0.1/a","http://user@v2.douyinvod.com/a",
                "http://v2.douyinvod.com:8080/a","https://invalid.example/a",null,start})
            assertNull(Parser.redirect(start,bad,true,false));
        assertEquals("https://v1.douyinvod.com/b",Parser.redirect(start,"/b",true,false));
    }
    @Test public void routedVideoKeepsSignedURLs(){
        String start="https://v5-ex-wha.douyinvod.com/video/clip";
        String path="/v5-ex-wha.douyinvod.com/new/clip.mp4?signature=s%2Ft+u";
        String first="https://route.vegslb.com"+path+"&real_host=djUtZXgtd2hhLmRvdXlpbnZvZC5jb20=";
        String second="https://route.bdcgslb.com"+path+"&real_host=djUtZXgtd2hhLmRvdXlpbnZvZC5jb20%3D";
        assertEquals(first,Parser.redirect(start,first,true,false));
        assertEquals(second,Parser.redirect(first,second,true,false));
        assertEquals(start,Parser.redirect(second,start,true,false));
        String directRoute="https://route.bdcgslb.com"+path;
        assertEquals(directRoute,Parser.redirect(start,directRoute,true,false));
        for(String raw:new String[]{first,second,directRoute}){
            assertFalse(Parser.allowed(raw,true));
            assertFalse(Parser.allowed(raw,false));
            assertNull(Parser.redirect(start,raw,false,false));
            assertEquals(0,Parser.videoURLs(new JSONArray().put(raw)).length());
        }
    }
    @Test public void routedVideoRejectsWrongOrigin(){
        String start="https://v3.douyinvod.com/clip.mp4";
        String route="https://route.vegslb.com/v3.douyinvod.com/clip.mp4?real_host=v3.douyinvod.com";
        assertEquals(route,Parser.redirect(start,route,true,false));
        for(String bad:new String[]{
            route.replace("route.vegslb.com","route.vegslb.com.example.org"),
            route.replace("route.vegslb.com","route.vegslb.com:8443"),
            route.replace("route.vegslb.com","user@route.vegslb.com"),
            route.replace("/v3.","/v4."),route.replace("/v3.","/user@v3."),
            route.replace("v3.douyinvod.com","evil.example.org"),
            route.replace("clip.mp4","aweme/v1/playwm/"),
            route+"&real%5Fhost=v3.douyinvod.com",route+"x",route.replace("=v3.douyinvod.com","=***"),
            "https://route.vegslb.com/no-resource","https://route.bdcgslb.com/127.0.0.1/clip"
        }){
            assertNull(bad,Parser.redirect(start,bad,true,false));
            assertNull(bad,Parser.redirect(bad,start,true,false));
        }
    }
    @Test public void refreshOnceAndOnlySameWork()throws Exception{
        String id="12345678901",page="https://www.douyin.com/video/"+id;
        String v="https://v1.douyinvod.com/";
        JSONArray old=Parser.plan(new JSONObject("{candidates:[{kind:'video',url:'"+v+"a'}]}"),true);
        JSONArray fresh=Parser.plan(new JSONObject("{candidates:[{kind:'video',url:'"+v+"a',alternativeURLs:['"+v+"b']}]}"),true);
        JSONArray result=Parser.renewedVideo(id,page,old,fresh);
        assertEquals(v+"b",result.getJSONObject(0).getJSONArray("urls").getString(0));
        assertEquals(0,Parser.renewedVideo(id,page,result,fresh).length());
        assertEquals(0,Parser.renewedVideo(id,page+"2",old,fresh).length());
        assertEquals(0,Parser.renewedVideo(id,page,old,old).length());
        fresh.getJSONObject(0).remove("standalone");
        assertEquals(0,Parser.renewedVideo(id,page,old,fresh).length());
    }
    @Test public void movieDimensions(){
        assertEquals(720,MovieShare.height(1920,1080));
        assertEquals(1280,MovieShare.height(1080,1920));
        assertEquals(480,MovieShare.height(640,480));
        assertEquals(720,MovieShare.height(1080,1080));
    }
    @Test public void edgeOnlyAsVideoRedirect(){
        String from="https://v3.douyinvod.com/video/x";
        String to="https://v123456789012345678901234.free-lbv3.idouyinvod.com/video/x?sig=a%2Fb";
        assertEquals(to,Parser.redirect(from,to,true,false));
        assertEquals(from,Parser.redirect(to,from,true,false));
        assertFalse(Parser.allowed(to,true));
        assertNull(Parser.redirect(from,to,false,false));
        assertNull(Parser.redirect(from,to.replace("https:","http:"),true,false));
        assertNull(Parser.redirect(from,to.replace(".com/",".com.evil.org/"),true,false));
        assertNull(Parser.redirect("https://www.douyin.com/video/x",to,true,false));
    }
    @Test public void signedURLSelectionPreservesBytes()throws Exception{
        String base="https://v3.douyinvod.com/video/x?";
        String old=base+"x-expires=1700000000",soon=base+"Expires=1700000030000";
        String usable=base+"x-expires=1700000500&sig=a%2Fb",relative=base+"expire=60";
        JSONArray result=Parser.current(new JSONArray().put(old).put(soon).put(usable).put(relative),1700000000L);
        assertEquals(3,result.length());
        assertEquals(usable,result.getString(0));
        assertEquals(relative,result.getString(1));
        assertEquals(soon,result.getString(2));
    }
    @Test public void refreshPrefersNewSignatureAndRetainsUnusedMirrors()throws Exception{
        String id="123456789012",page="https://www.douyin.com/video/"+id;
        String base="https://v3.douyinvod.com/video/a?sig=";
        JSONObject old=Parser.item("1v",true,new JSONArray().put(base+"a").put(base+"b").put(base+"c"))
            .put("standalone",true).put("attempted",new JSONArray().put(base+"a"));
        JSONObject fresh=Parser.item("1v",true,new JSONArray().put(base+"expired&x-expires=1700000000").put(base+"new%2F1"))
            .put("standalone",true);
        JSONArray result=Parser.renewedVideo(id,page,new JSONArray().put(old),new JSONArray().put(fresh));
        JSONArray urls=result.getJSONObject(0).getJSONArray("urls");
        assertEquals(base+"new%2F1",urls.getString(0));
        assertEquals(base+"b",urls.getString(1));
        assertEquals(base+"c",urls.getString(2));
        assertEquals(5,Parser.attempts(urls,1).length());
        assertEquals(2,Parser.untried(old).length());
    }
}
