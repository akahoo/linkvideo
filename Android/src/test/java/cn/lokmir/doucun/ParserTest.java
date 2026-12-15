package cn.lokmir.doucun;
import org.junit.Test;
import org.json.*;
import static org.junit.Assert.*;

public class ParserTest {
    @Test public void pages(){
        assertEquals("https://v.douyin.com/abc/",Parser.link("作品 https://v.douyin.com/abc/ 复制"));
        assertNull(Parser.link("https://douyin.com.evil.com/"));
        assertNull(Parser.link("https://douyin.com@evil.com/"));
        assertNull(Parser.link("https://v.douyin.com/a https://v.douyin.com/b"));
        assertFalse(Parser.allowed("http://v.douyin.com/a",true));
        assertFalse(Parser.allowed("https://127.0.0.1/a",true));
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
}
