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
}
