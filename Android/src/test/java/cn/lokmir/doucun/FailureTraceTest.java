package cn.lokmir.doucun;
import org.junit.Test;
import org.json.*;
import static org.junit.Assert.*;

public class FailureTraceTest {
    @Test public void exportOnlySafeFieldsAndLastThreeAttempts()throws Exception{
        FailureTrace t=new FailureTrace();
        String route="https://aweme.snssdk.com/aweme/v1/play/?line=2&token=SECRET";
        JSONObject photo=new JSONObject().put("kind","image").put("pairedVideoURLs",new JSONArray().put(route));
        t.page(new JSONObject().put("workResponsePending",true).put("candidates",new JSONArray().put(photo)),2);
        for(int i=0;i<4;i++){
            t.begin();t.response(403,2,"https://v3.douyinvod.com/private?sig=SECRET");
            t.failed(i,route,new java.io.IOException("SECRET"),30,22);
        }
        String result=t.summary();
        assertTrue(result.contains("等待中")&&result.contains("配对 1")&&result.contains("线路2"));
        assertTrue(result.contains("HTTP 403")&&result.contains("30 ms"));
        assertFalse(result.contains("SECRET")||result.contains("private")||result.contains("aweme/v1")||result.contains("尝试 0/"));
        t.reset();assertEquals("",t.summary());
    }
}
